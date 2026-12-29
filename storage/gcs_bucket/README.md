# Cloud Storage bucket

Creates a private Google Cloud Storage bucket with object versioning, soft
delete, lifecycle rules, optional Autoclass, an optional retention policy, CORS
rules, an optional customer-managed encryption key, access logs, requester
pays, and additive IAM grants.

This is the Google Cloud counterpart of `storage/s3` and backs the
`rvn-gcp-bucket` module definition.

## Usage

```hcl
module "uploads" {
  source = "git::https://github.com/ravionhq/modules.git//storage/gcs_bucket?ref=rvn-gcp-bucket@0.1.0"

  project_id = "acme-data-123"
  region     = "us-central1"
  name       = "acme-app-uploads"

  lifecycle_rules = [
    { action = "Delete", with_state = "ARCHIVED", days_since_noncurrent_time = 30 },
    { action = "SetStorageClass", storage_class = "COLDLINE", age = 90, matches_prefix = ["reports/"] },
    { action = "AbortIncompleteMultipartUpload", age = 7 },
  ]

  iam_members = {
    app-writer = {
      role   = "roles/storage.objectUser"
      member = google_service_account.app.member
    }
  }

  labels = {
    environment = "production"
  }
}
```

A dual-region bucket of two regions you choose, and a multi-region bucket:

```hcl
location_type              = "dual-region"
location                   = "US"
dual_region_data_locations = ["us-east4", "us-west1"]
```

```hcl
location_type = "multi-region"
location      = "EU"
```

## Secure defaults

| Setting | Default | Notes |
| --- | --- | --- |
| Uniform bucket-level access | Always on | Not an input. IAM is the only access control; object ACLs are disabled. |
| `public_access_prevention` | `enforced` | `inherited` allows public grants unless the organization policy `storage.publicAccessPrevention` enforces prevention. |
| `versioning_enabled` | `true` | Noncurrent versions are billed until a lifecycle rule deletes them. |
| `soft_delete_retention_days` | `7` | 7 to 90, or 0 for off. Always sent, so the bucket never keeps a stale server value. |
| `retention_policy_lock_enabled` | `false` | Locking is permanent. See below. |
| `force_destroy_enabled` | `false` | Destroying a bucket that holds objects fails. |

The module enables `storage.googleapis.com` and leaves it enabled on destroy.

## What the module refuses

Variable validations and a precondition refuse, at plan, combinations Cloud
Storage would refuse at apply or would accept without effect:

- Bucket names outside [Google's naming rules](https://cloud.google.com/storage/docs/buckets#naming):
  characters, 3-63 characters (222 with dots, 63 per dot-separated part), an IP
  address, a `goog` prefix, or `google` and close misspellings.
- A location code that does not match `location_type`, and
  `dual_region_data_locations` that are not exactly two regions of a
  dual-region.
- Autoclass with a `storage_class` other than `STANDARD`, or with lifecycle
  rules that use `SetStorageClass` or `matches_storage_class`.
- `AbortIncompleteMultipartUpload` rules with conditions other than `age`,
  `matches_prefix`, and `matches_suffix`; rules with no condition;
  `SetStorageClass` to `STANDARD`, which Cloud Storage never transitions to.
- `allUsers` and `allAuthenticatedUsers` grants while public access prevention
  is `enforced`, and the same role and member granted twice. Like the provider,
  this compares members without letter case, except `allUsers`,
  `allAuthenticatedUsers`, and `principal:`, `principalSet:`, and
  `principalHierarchy:` members.
- A Cloud KMS key in a location other than the bucket's (`europe` for `EU`).
- A lock without a retention period.

## IAM grants

`iam_members` is a map of named grants. Each becomes one
`google_storage_bucket_iam_member`, which adds one member to one role and
leaves every other binding on the bucket alone, so grants made by other
modules or by hand stay. That includes the legacy grants every new bucket
gives the project's owners, editors, and viewers: a runner with the Editor
role updates the bucket and its IAM through them.

Grants are keyed by their names, never by member, so a member known only after
apply, such as `google_service_account.app.member`, plans normally; a list
keyed by position would instead remove and re-add the grants after a removed
one. Avoid renaming a key: the apply removes and adds the same binding at once
and can leave it missing until the next apply.

## Retention policy lock

`retention_policy_lock_enabled` locks the retention policy. Locking cannot be
undone: the policy can never be removed or shortened, the bucket cannot be
deleted until every object has met the retention period, and Google places a
lien on the project that blocks deleting it.

The Google provider plans to **replace** the bucket when a locked policy is
unlocked or removed in configuration. While the lock is on, the module sets
`deletion_policy = "PREVENT"`, which the provider reads from state, so turning
the lock off or destroying the module fails instead. To retire a locked
bucket, wait until every object has met the retention period, delete the
objects and the bucket with `gcloud storage rm --recursive gs://<bucket>`, and
then destroy the module; the refresh finds the bucket gone.

Retention policies and object versioning can be combined.

## A refused destroy removes the grants

A destroy deletes the `iam_members` grants before the bucket, so when Cloud
Storage then refuses to delete the bucket, because it still holds objects
without `force_destroy_enabled` or its retention policy is locked, the bucket
and its data stay but the module's grants are gone. The next apply restores
them.

## Lifecycle rules

Each rule takes one `action` (`Delete`, `SetStorageClass` with a
`storage_class`, or `AbortIncompleteMultipartUpload`) on objects that match
every condition it sets:

| Condition | Matches |
| --- | --- |
| `age` | Days since creation. 0 matches from the first midnight UTC after creation. |
| `days_since_noncurrent_time` | Days since a version became noncurrent |
| `days_since_custom_time` | Days since the object's `Custom-Time`; objects without it never match |
| `num_newer_versions` | Versions with at least this many newer versions (1 or more) |
| `with_state` | `LIVE`, `ARCHIVED` (noncurrent versions), or `ANY` |
| `matches_prefix`, `matches_suffix` | Object names starting or ending with any value |
| `matches_storage_class` | Objects in one of `STANDARD`, `NEARLINE`, `COLDLINE`, `ARCHIVE` |

The provider drops a zero `age`, `days_since_noncurrent_time`, or
`days_since_custom_time` unless its `send_*_if_zero` flag is set; the module
sets the flag whenever the value is 0, so a zero means what it says.

## Customer-managed encryption

Set `kms_key_name` to encrypt new objects with a Cloud KMS key. The key must be
in the Cloud KMS location matching the bucket's location code: the region,
`us`/`europe`/`asia` for a multi-region, the pair's code such as `nam4` for a
predefined dual-region, or the area's code such as `us` for a configurable
dual-region. Cloud KMS has no `eu` location; its EU multi-region is `europe`,
so `EU` buckets, multi-region and configurable dual-region alike, need a key in
`europe`. Every other location code the module offers has a KMS location of
the same name in lowercase.

The project's Cloud Storage service agent,
`service-<project number>@gs-project-accounts.iam.gserviceaccount.com`, needs
`roles/cloudkms.cryptoKeyEncrypterDecrypter` on the key **before** apply,
because Cloud Storage checks it when it creates the bucket. The module requires
this grant instead of making it:

- One service agent serves every bucket in the project. If each bucket module
  granted it as an additive `google_kms_crypto_key_iam_member`, destroying any
  one of them would remove the binding the project's other buckets on that key
  still use.
- Keys usually live in a separate security project whose IAM the bucket's
  Terraform runner should not control.

Grant it once per project and key; the command creates the service agent if
the project has none yet:

```bash
gcloud storage service-agent --project=<project> --authorize-cmek=<key>
```

In Terraform, the `google_storage_project_service_account` data source returns
the agent (creating it if needed) for a `google_kms_crypto_key_iam_member`
managed once, next to the key.

## Access logs

`access_log_bucket` turns on hourly usage logs and daily storage logs. The log
bucket must grant `group:cloud-storage-analytics@google.com` the role
`roles/storage.objectCreator`; with another instance of this module, add that
grant to its `iam_members`. Cloud Audit Logs are usually the better record of
access.

## Requirements

| Name | Version |
|------|---------|
| opentofu/terraform | >= 1.10.0 |
| google | >= 8.1 |

Credentials come from Application Default Credentials (for example a Ravion
runner VM's service account).

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| project_id | Project to create the bucket in | `string` | n/a | yes |
| region | Provider region, and the bucket's region when `location_type` is `region` | `string` | n/a | yes |
| name | Bucket name. Global, public, and immutable | `string` | n/a | yes |
| location_type | `region`, `dual-region`, or `multi-region` | `string` | `"region"` | no |
| location | Multi-region (`US`, `EU`, `ASIA`), predefined dual-region (`ASIA1`, `EUR4`, `EUR5`, `EUR7`, `EUR8`, `NAM4`), or configurable dual-region area (`ASIA`, `AU`, `CA`, `DE`, `EU`, `IN`, `IT`, `US`). Null for a regional bucket | `string` | `null` | no |
| dual_region_data_locations | The two regions of a configurable dual-region | `list(string)` | `[]` | no |
| storage_class | `STANDARD`, `NEARLINE`, `COLDLINE`, or `ARCHIVE` | `string` | `"STANDARD"` | no |
| autoclass_enabled | Let Cloud Storage manage storage classes per object | `bool` | `false` | no |
| autoclass_terminal_storage_class | `NEARLINE` or `ARCHIVE` | `string` | `"NEARLINE"` | no |
| public_access_prevention | `enforced` or `inherited` | `string` | `"enforced"` | no |
| iam_members | Named grants: `{ <name> = { role, member } }` | `map(object)` | `{}` | no |
| versioning_enabled | Keep noncurrent versions | `bool` | `true` | no |
| soft_delete_retention_days | 0, or 7 to 90 | `number` | `7` | no |
| retention_period_days | Retention policy in days, 1 to 36500. Null for none | `number` | `null` | no |
| retention_policy_lock_enabled | Lock the retention policy, permanently | `bool` | `false` | no |
| lifecycle_rules | `action`, optional `storage_class`, and the conditions above | `list(object)` | `[]` | no |
| cors_rules | `origins`, `methods`, optional `response_headers` and `max_age_seconds` | `list(object)` | `[]` | no |
| kms_key_name | Cloud KMS key ID for default encryption | `string` | `null` | no |
| access_log_bucket | Bucket that receives access logs | `string` | `null` | no |
| access_log_object_prefix | Prefix of log objects. Null uses the bucket name | `string` | `null` | no |
| requester_pays_enabled | Bill requests to the requester's project | `bool` | `false` | no |
| force_destroy_enabled | Delete all objects on destroy | `bool` | `false` | no |
| labels | Labels for the bucket, rewritten to label syntax | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| name | Name of the bucket |
| url | `gs://<name>` |
| self_link | Self link of the bucket |
| location | Location code, such as `US-CENTRAL1`, `NAM4`, or `US` |
| project_id | Project that owns the bucket |
