# Ravion AWS account module (Terraform)

Connects one AWS account to Ravion with **OIDC federation**, as a Terraform
module. It is the alternative to Ravion's CloudFormation template for teams
that manage their infrastructure with Terraform or OpenTofu: both create the
same roles with exactly the same permissions, and Ravion offers both when you
connect an account. Use one or the other for a Ravion connection, not both:
they create roles with the same names.

No AWS access keys are created or shared. Ravion's credentials broker signs a
short-lived token with `https://oidc.ravion.com`, AWS STS exchanges it for
temporary credentials of one of the roles this module creates, and the
broker scopes every session to the work it is for.

Version: [`VERSION`](VERSION) · Changes: [`CHANGELOG.md`](CHANGELOG.md) ·
Roles and policies: [`iam.gen.tf.json`](iam.gen.tf.json) (generated,
do not edit).

## Usage

Get your connection ID from Ravion (**Settings → AWS accounts → Connect**,
then **Terraform**). With Terraform 1.15+ or OpenTofu 1.12+:

```hcl
variable "ravion_aws_account_version" {
  type    = string
  const   = true
  default = "1.0.77"
}

module "ravion_aws_account" {
  source  = "providers.ravion.com/ravion/account/aws"
  version = var.ravion_aws_account_version

  ravion_id = "awsact_example"

  # Optional: the products you use (all default to true).
  # enable_deployments = true
  # enable_terraform   = true
  # enable_sandboxes   = true
}
```

On earlier releases (Terraform 1.5+), omit the variable block and use the
literal `version = "1.0.77"` instead. Configure the AWS provider with
credentials that can manage IAM in the account. Any region works.

Set **`RAVION_API_TOKEN`** in the environment running `apply` and `destroy`
to a personal or service-account Ravion API key from the same organization.
For a restricted key, select `cloudAccount:read` and `cloudAccount:update`.
Use a masked CI secret or a hidden prompt. Never put the key in HCL, a variable
file or a command line. The callback uses `curl` and reads the key only at
runtime; Terraform does not store it in the plan or state. `init` and `plan`
need no Ravion key. Set `send_callback = false` to skip both reports.

At the end of apply, Ravion checks it can assume each reported role before
marking the account connected. If verification fails, fix the roles and run
`terraform apply -replace='module.ravion_aws_account.terraform_data.callback[0]'` to
report again. Rotating the key alone does not trigger another report.

| Variable             | Default | Purpose                                                                                                                                                                    |
| -------------------- | ------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ravion_id`          |         | Your AWS account's id in Ravion. The roles are named `rvn-<ravion_id>` and trust only tokens Ravion issues for this id.                                                    |
| `enable_deployments` | `true`  | Create the deployments role.                                                                                                                                               |
| `enable_terraform`   | `true`  | Create the Terraform role, the only one that can give a pipeline step `AdministratorAccess`.                                                                               |
| `enable_sandboxes`   | `true`  | Create the CI pipelines, GitHub runners and sandboxes role (also created when deployments or Terraform are enabled).                                                       |
| `oidc_provider_arn`  | `""`    | An existing IAM OIDC provider for `https://oidc.ravion.com`. An account holds one provider per issuer: set this when another Ravion connection already created it.         |
| `callback_url`       | Ravion  | `https://api.ravion.com/internal/aws-account/terraform-callback` or the same path on `http://localhost` or `http://127.0.0.1` with an optional port for local development. |
| `send_callback`      | `true`  | Report the setup to Ravion. Ravion does not use the roles until it has the report.                                                                                         |

## What it creates

| Resource                                                                             | Purpose                                                                                                                                                                                   |
| ------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| IAM OIDC provider for `https://oidc.ravion.com`                                      | Lets the roles trust Ravion's tokens (unless `oidc_provider_arn` names an existing one).                                                                                                  |
| Role `rvn-<ravion_id>` and policies `rvn-<ravion_id>-broker`, `-deploy`, `-deploy-2` | Account-wide work: regions, networks, quotas and the broker's session permissions.                                                                                                        |
| Roles `rvn-<ravion_id>-deployments`, `-terraform`, `-sandboxes` and their policies   | One role per product you enable. Each holds only the permissions of that product.                                                                                                         |
| Inline policy `RavionPolicy` on every role                                           | `EnforceBrokerSourceIp` denies any call that does not come from Ravion's credentials broker. `ProtectRavionStackRoles` stops a Ravion role from changing Ravion's own roles and policies. |
| Trust policy of every role                                                           | Only Ravion's issuer, only tokens for this `ravion_id`, only from the broker's addresses.                                                                                                 |
| `terraform_data.callback`                                                            | Posts the role ARNs and version to Ravion. Runs again when those values, permissions, trust or the callback URL change.                                                                   |
| `terraform_data.disconnect`                                                          | On `terraform destroy`, tells Ravion the roles are going away before they are deleted. Best effort.                                                                                       |

The callback body:

```json
{
  "event": "apply",
  "ravion_id": "…",
  "aws_account_id": "123456789012",
  "role_arn": "arn:aws:iam::123456789012:role/rvn-…",
  "deployments_role_arn": "arn:aws:iam::123456789012:role/rvn-…-deployments",
  "terraform_role_arn": "arn:aws:iam::123456789012:role/rvn-…-terraform",
  "sandboxes_role_arn": "arn:aws:iam::123456789012:role/rvn-…-sandboxes",
  "role_version": "1.0.77"
}
```

A disabled product's role is reported as `""`.

## Versions

Each version is tagged `rvn-aws-account@<version>` in this repository. The
version is Ravion's role version: Ravion's CloudFormation template of the
same version grants exactly the same permissions, and
[`CHANGELOG.md`](CHANGELOG.md) says what each version changes. When Ravion
shows an update, change the version, run `terraform init -upgrade` and
review `terraform plan` before applying.

## Uninstalling

`terraform destroy` reports the disconnection before removing the roles.
If `RAVION_API_TOKEN` is missing or the report fails, destroy still removes
the roles. Check the connection in Ravion and disconnect it manually if needed.
