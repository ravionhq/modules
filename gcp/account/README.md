# Ravion GCP account module (Terraform)

Connects one Google Cloud project to Ravion with **workload identity
federation**. No service account keys are created or shared: Ravion's
credentials-broker signs a short-lived OIDC token, Google STS exchanges it for
a federated token, and the broker impersonates one of the service accounts
this module creates. The customer runs the module from Cloud Shell with their
own credentials (see [`tutorial.md`](tutorial.md)); it ends by reporting the
setup to Ravion, which verifies it before marking the connection connected.

Version: [`VERSION`](VERSION) · Changes: [`CHANGELOG.md`](CHANGELOG.md) ·
Purposes and permissions: [`catalog.gen.tf.json`](catalog.gen.tf.json)
(generated, do not edit).

## Names

Several Ravion connections can share a project. Each one owns its own pool,
provider, service accounts and custom roles, and its own Terraform state.
Their names end in the connection's suffix: the first 8 hex digits of the
SHA-256 of the connection id (`ravion_account_id`). Below, `ravion-runner`
stands for `ravion-runner-<suffix>` and `ravion_read` for
`ravion_read_<suffix>`. The pool id is `ravion-<suffix>-<random>`, with 4
random hex digits chosen once per install (see "Uninstalling and
reinstalling"). The enabled APIs are shared: the setup never disables them.

## Products

The setup always creates the core connection: the workload identity pool and
provider, the `read` and `ops` tiers, and their bindings. `products` adds the
Ravion products you use (both by default; Ravion's setup command passes the
ones you chose):

| Product     | Adds                                                                                                                                                                                                                              |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `sandboxes` | CI pipelines, GitHub runners and sandboxes: the `compute` and `sandbox` tiers, `ravion-runner` and `ravion-sandbox-host`, their act-as grants, the sandbox host's token creation on `ravion-runner`, and `sandbox_host_sa_roles`. |
| `terraform` | Terraform plan and apply steps: the `deploy` tier, and `runner_sa_roles` on `ravion-runner`, which the steps run as. Requires `sandboxes`, whose runner the steps run on.                                                         |

With `sandboxes` alone, `ravion-runner` gets no project roles: steps run
without access to the project. Removing a product and applying again removes
what the setup created for it.

## What it creates

| Resource                                                                                               | Purpose                                                                                                                                                                                                                                                                                                               |
| ------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `google_project_service` (×12)                                                                         | Enables the APIs Ravion calls (`enable_apis = false` to skip).                                                                                                                                                                                                                                                        |
| Workload identity pool `ravion-<suffix>-<random>` + OIDC provider `ravion-<connection>`                | Trusts `issuer_uri` (default `https://oidc.ravion.com`). No `allowed_audiences`, so tokens must carry the provider's own resource name as `aud`.                                                                                                                                                                      |
| Provider attribute condition                                                                           | Only tokens minted for **this** connection (`rvn:connection == ravion_account_id`, `sub == rvn:gcp:<id>:purpose:<rvn:purpose>`) by Ravion's API or automation workers (`rvn:caller_service in allowed_callers`). Ravion is a multi-tenant issuer, so this condition is what keeps other Ravion customers' tokens out. |
| Attribute mapping                                                                                      | `google.subject = sub`, `attribute.connection`, `attribute.purpose`, `attribute.caller` from the `rvn:*` claims. Audit logs show the subject, so every call names its Ravion purpose.                                                                                                                                 |
| Tier service accounts `ravion-read`, `ravion-ops`, `ravion-compute`, `ravion-sandbox`, `ravion-deploy` | What Ravion impersonates, for the products installed. Each holds a project custom role `ravion_<tier>` with exactly the permissions of its purposes.                                                                                                                                                                  |
| `roles/iam.workloadIdentityUser` per purpose                                                           | On each tier service account, for `principalSet://…/attribute.purpose/<purpose>` of that tier's purposes only. A token for `logs-read` cannot impersonate `ravion-deploy`.                                                                                                                                            |
| `ravion-runner`                                                                                        | Attached to the VMs that run pipeline steps and Terraform (`sandboxes`). Holds `runner_sa_roles` with `terraform`.                                                                                                                                                                                                    |
| `ravion-sandbox-host`                                                                                  | Attached to sandbox hosts (`sandboxes`). Holds `sandbox_host_sa_roles`.                                                                                                                                                                                                                                               |
| `roles/iam.serviceAccountUser`                                                                         | `ravion-compute` on `ravion-runner`, `ravion-sandbox` on `ravion-sandbox-host` only (never project-wide).                                                                                                                                                                                                             |
| `terraform_data.callback`                                                                              | `curl`s `callback_url` with `Authorization: Bearer <onboarding_token>` and the JSON below. Re-runs whenever the reported setup changes.                                                                                                                                                                               |

Callback body:

```json
{
  "ravion_account_id": "gcpact_…",
  "project_id": "my-project",
  "project_number": "123456789012",
  "workload_identity_provider": "projects/123456789012/locations/global/workloadIdentityPools/ravion-1a2b3c4d-9f3e/providers/ravion-…",
  "pool_id": "ravion-1a2b3c4d-9f3e",
  "provider_id": "ravion-…",
  "issuer_uri": "https://oidc.ravion.com",
  "service_accounts": {
    "read": "ravion-read-1a2b3c4d@…",
    "ops": "…",
    "compute": "…",
    "sandbox": "…",
    "deploy": "…"
  },
  "attached_service_accounts": {
    "runner": "ravion-runner-1a2b3c4d@…",
    "sandbox-host": "ravion-sandbox-host-1a2b3c4d@…"
  },
  "setup_version": "1.3.0",
  "products": ["sandboxes", "terraform"]
}
```

## Tiers and custom roles

GCP has no session policies, so Ravion's per-purpose scoping on GCP is the
**tier**. Every tier uses a custom role generated from the purpose catalog;
no predefined role is used for the tiers. Predefined roles are only used for
the two attached service accounts, where the customer decides the scope:

| Tier      | Custom role      | Product     | Notes                                                                                                                                                                                                |
| --------- | ---------------- | ----------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `read`    | `ravion_read`    | core        | Inventory, logs, metrics, images, and the healthcheck.                                                                                                                                               |
| `ops`     | `ravion_ops`     | core        | Secret Manager reads, log/metric writes, object uploads to existing buckets.                                                                                                                         |
| `compute` | `ravion_compute` | `sandboxes` | Runner VM lifecycle; may act as `ravion-runner` only.                                                                                                                                                |
| `sandbox` | `ravion_sandbox` | `sandboxes` | Sandbox hosts, their buckets and firewall rules; may act as `ravion-sandbox-host` only.                                                                                                              |
| `deploy`  | `ravion_deploy`  | `terraform` | Project IAM policy, service accounts, services. **Project-administrator equivalent** (`resourcemanager.projects.setIamPolicy`), which mirrors the AWS `deploy-infrastructure` purpose (`Action: *`). |

`runner_sa_roles` defaults to `roles/editor`: the AWS equivalent runs applies
with `AdministratorAccess`, so Terraform can create whatever a module
declares. Narrow it if you prefer; applies that need more fail with
permission errors. `roles/editor` cannot change IAM policies, so modules that
manage IAM also need `roles/resourcemanager.projectIamAdmin`.

Limits that matter: a custom role holds at most 3,000 permissions and a
project at most 300 custom roles (each connection creates up to five); the
attribute condition is at most 4,096 characters.

## Versions

Each version is tagged `rvn-gcp-account@<version>` in this repository, and
[`CHANGELOG.md`](CHANGELOG.md) says what it changes. The setup command Ravion
shows fetches that tag, checks that its files are exactly the ones Ravion
expects for the version (by their git tree id), and copies the module into
`~/ravion-gcp-account/<connection id>` in Cloud Shell. To see what an upgrade
changes before applying it, diff the two tags, or run `terraform plan` with the
new version.

## Terraform state

You choose where the setup keeps its Terraform state when Ravion gives you the
setup command.

- **Ravion's state backend** (the default): a workspace named
  `gcp-account-<connection id>`, so the state does not depend on one person's
  Cloud Shell home, and two runs cannot apply at once (the workspace is locked
  while Terraform runs). The command writes the backend configuration to
  `ravion-state-backend.tf` next to the module and hands Terraform a token,
  valid for a few hours, that reads and writes that one workspace only.
- **Your own backend**: add a backend configuration to the setup directory,
  for example `~/ravion-gcp-account/<connection id>/backend.tf` with a `gcs`
  backend. Until there is one, the command installs the module and stops,
  saying where to put it, so the state never ends up in a local file by
  accident. Upgrades replace only the module's own files, so yours stays.

Existing state moves with the choice on the next run: a local
`terraform.tfstate` from an install before the state backend, or the state of
the other backend when you switch (the old copy is kept as
`terraform.tfstate.migrated`). Switching to Ravion's state backend saves your
backend's state, then asks you to remove your backend block and run the
command again. A backend that already holds other state refuses the move, and
the command stops.

With Ravion's state backend, Ravion also gives you a command that saves the
current state to `~/ravion-gcp-account/<connection id>.tfstate`.

Ravion never holds `iam.roles.update` on its own roles: upgrades always run
with your credentials.

## Uninstalling and reinstalling

`terraform destroy` removes everything, after which Ravion can no longer reach
the project. Ravion gives you the command for it, which works from any Cloud
Shell since the state is in Ravion's state backend. Google keeps deleted
workload identity pools for 30 days and blocks their ids in that time, so
each install picks a new random part for its pool id and a reinstall never
collides with the pool it deleted. Deleted custom roles are undeleted by the
Google provider when recreated, and deleted service account ids can be reused
at once.

## Org policies that can block the setup

- `constraints/iam.workloadIdentityPoolProviders` must allow
  `https://oidc.ravion.com`.
- `constraints/iam.allowedPolicyMemberDomains` (domain-restricted sharing) may
  reject `principalSet://` members.
- `constraints/iam.disableServiceAccountCreation` blocks the service accounts.
