# AWS ACM Certificate Module

Requests an AWS Certificate Manager (ACM) **public** certificate using **DNS validation**. By default the module only creates the certificate request and **outputs the validation CNAME records** for you to add at your DNS provider. Optional flags enable automatic **Route53** validation records and/or **waiting** until the certificate is issued.

## Features

- DNS validation (`aws_acm_certificate` with `validation_method = DNS`)
- **Default**: output `validation_records` (CNAME name, type, value per domain); no Route53 resources; no blocking wait
- **Optional**: `route53_validation_records_creation_enabled` + `route53_zone_id` to create validation CNAMEs in a single Route53 public hosted zone
- **Optional**: `certificate_validation_wait_enabled` to add `aws_acm_certificate_validation` (apply waits until the certificate is **ISSUED**)
- Ordered domain list with the first domain as primary and the remaining domains as Subject Alternative Names (SANs)
- ECDSA P-384 key (`key_algorithm = EC_secp384r1`)
- Tags and `create_before_destroy` lifecycle on the certificate
- Upgrades never delete a certificate that may still be in use (see below)

## Key algorithm

Certificates use ECDSA P-384 (`EC_secp384r1`). This is a deliberate classical choice until ACM issues ML-DSA certificates: ACM, CloudFront, ALB, NLB and API Gateway accept only RSA and ECDSA certificates today. Key exchange is post-quantum separately, through the load balancer's TLS policy.

Every service this certificate attaches to accepts P-384: CloudFront (ECDSA 256- and 384-bit), Application Load Balancers (all ECDSA certificates), Network Load Balancers (ECDSA 256, 384 and 521) and API Gateway custom domains.

### Upgrading from 1.1.x or 1.2.0

ACM can't change a certificate's key, so the first apply on 1.2.1 requests a new P-384 certificate and **stops managing the old one without deleting it**:

1. The new certificate (`aws_acm_certificate.p384`) validates with the **same DNS CNAME records** as the old one, because ACM derives the validation record from the AWS account and domain. Records at another DNS provider need no change. Route53 validation records (when enabled) are recreated with the same name and value; the few seconds without the record affect only validation, not traffic.
2. With `certificate_validation_wait_enabled`, `certificate_arn` comes from the validation resource, so it's known only once the new certificate is **ISSUED**, and consumers never attach a pending certificate.
3. The old certificate leaves Terraform state (`removed` with `destroy = false`) and stays in ACM, so whatever uses it keeps serving. Consumers in the same stack switch to the new ARN in the same apply; consumers in another stack switch when that stack applies. Ravion starts a referencing module's run after this one succeeds.
4. Once the old certificate's **In use by** list in ACM is empty, delete it with `retired_certificate_arns` (below) or in ACM. Left alone, it isn't renewed and expires.

1.2.0 deleted the old certificate in the same apply instead. That fails when another stack uses the certificate, because ACM refuses to delete a certificate in use and Ravion runs the consuming stack only after this one succeeds. Skip 1.2.0; on 1.2.1 a stack that already applied 1.2.0 gets one more new certificate the same way.

Without `certificate_validation_wait_enabled`, the new certificate may still be `PENDING_VALIDATION` for a few minutes after this stack applies; a consumer applied in that window fails without changing its listener, so check `certificate_status` is `ISSUED` first.

### Deleting the old certificate with Terraform (2.0.0)

`retired_certificate_arns` deletes the certificates 1.2.1 stopped managing, in two applies (the module must be the root configuration, see Usage):

1. Add the old certificate's ARN and apply. The `import` block brings it into state as `aws_acm_certificate.retired["<arn>"]`; the plan shows an import and no changes (`ignore_changes = all`).
2. Apply every stack that uses the certificate so it switches to `certificate_arn`, and check that the old certificate's **In use by** list in ACM is empty.
3. Remove the ARN and apply. The plan shows one destroy, which deletes the certificate.

Remove an ARN only once nothing uses the certificate: ACM refuses to delete a certificate in use, and the provider retries for 20 minutes before the apply fails. A precondition rejects the ARN of the module's current certificate.

## Regional notes

- **Application Load Balancers**: Use an ACM certificate in the **same AWS Region** as the ALB.
- **CloudFront**: The certificate must be in **us-east-1** (N. Virginia), regardless of where other resources live.

## Usage

**Root module only from 2.0.0.** The `retired_certificate_arns` cleanup uses an `import` block, and Terraform and OpenTofu allow `import` blocks only in the root module, so 2.0.0 and later (and 1.3.0, the same module published before the major version bump) fail to load when called with a `module` block. Ravion runs this module as the root of its stack. To call it from your own configuration, stay on `rvn-acm-certificate@1.2.1`; the examples below apply to that version.

### Default — output CNAMEs only

Use this when DNS is managed outside this Terraform stack (or you will add records manually), and you do not want Terraform to wait for issuance on the first apply.

```hcl
module "cert" {
  source = "git::https://github.com/ravionhq/modules.git//security/acm_certificate?ref=rvn-acm-certificate@0.4.0"

  name    = "api"
  domains = ["api.example.com"]

  # route53_validation_records_creation_enabled = false # default
  # certificate_validation_wait_enabled          = false # default
}

# After apply: add module.cert.validation_records at your DNS provider, then optionally
# set certificate_validation_wait_enabled = true (and/or route53_validation_records_creation_enabled) and apply again.
```

### Full automation — Route53 records + wait for issuance

Use when all validation names can be created in **one** Route53 public hosted zone (typical for `example.com` and `*.example.com` in the same zone).

```hcl
module "cert" {
  source = "git::https://github.com/ravionhq/modules.git//security/acm_certificate?ref=rvn-acm-certificate@0.4.0"

  name                                        = "api"
  domains                                     = ["api.example.com"]
  route53_validation_records_creation_enabled = true
  route53_zone_id                             = aws_route53_zone.primary.zone_id
  certificate_validation_wait_enabled         = true

  tags = {
    Environment = "production"
  }
}
```

### Multiple domains

```hcl
module "cert" {
  source = "git::https://github.com/ravionhq/modules.git//security/acm_certificate?ref=rvn-acm-certificate@0.4.0"

  name = "app"
  domains = [
    "app.example.com",
    "www.example.com",
  ]
}
```

The first entry in `domains` is the certificate's primary domain. Every remaining entry becomes a Subject Alternative Name. Domain names must be unique.

### With Application Load Balancer

```hcl
module "cert" {
  source = "git::https://github.com/ravionhq/modules.git//security/acm_certificate?ref=rvn-acm-certificate@0.4.0"

  name    = "main"
  domains = ["api.example.com"]
}

module "alb" {
  source = "git::https://github.com/ravionhq/ravion-modules.git//networking/alb?ref=v1.0.0"

  name       = "main"
  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.public_subnet_ids

  https_listener_enabled = true
  certificate_arn       = module.cert.certificate_arn

  tags = {
    Environment = "production"
  }
}
```

Ensure the certificate is **ISSUED** before the ALB listener depends on a fully valid cert in all cases (defaults allow a **PENDING_VALIDATION** ARN until DNS is completed).

## Requirements

| Name              | Version   |
| ----------------- | --------- |
| opentofu/terraform | >= 1.10.0 |
| aws               | >= 5.0    |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| name | Name prefix for tagging the certificate | `string` | n/a | yes |
| domains | Ordered FQDNs for the certificate. The first is primary and the remainder are SANs. | `list(string)` | n/a | yes |
| tags | Tags for the ACM certificate | `map(string)` | `{}` | no |
| route53_validation_records_creation_enabled | Create Route53 CNAME validation records | `bool` | `false` | no |
| route53_zone_id | Route53 public hosted zone ID (required if `route53_validation_records_creation_enabled` is true) | `string` | `null` | no |
| certificate_validation_wait_enabled | Create `aws_acm_certificate_validation` and wait until issued | `bool` | `false` | no |
| retired_certificate_arns | ARNs of certificates the module stopped managing in 1.2.1. Adding an ARN imports it; removing it afterwards deletes it. | `list(string)` | `[]` | no |

## Outputs

| Name | Description |
|------|-------------|
| certificate_arn | ARN of the ACM certificate |
| certificate_status | ACM status string (e.g. `PENDING_VALIDATION`, `ISSUED`) |
| validation_records | List of objects with `domain_name`, `name`, `type`, `value` for DNS validation |

## Limitations (v1)

- **Single Route53 zone**: If you enable `route53_validation_records_creation_enabled`, all validation record names must be creatable in the supplied `route53_zone_id`. SANs that validate under a different zone are not supported in this module version; use default mode and create those records manually or split stacks.
- **Private CA / imported certificates**: Not supported; use dedicated workflows for those.

Provider and OpenTofu constraints are defined in [versions.tf](versions.tf).
