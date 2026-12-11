# Tailscale policy file

Manages a tailnet's policy file (access rules, groups, tag owners, SSH rules and
tests) with the `tailscale/tailscale` provider. The first run adopts the live
policy through an `import` block, so the plan shows the difference instead of
failing.

Ravion module definition: `rvn-tailscale-acl`.

## Usage

```hcl
module "tailscale_policy" {
  source = "github.com/ravionhq/modules//security/tailscale_acl"

  policy = file("${path.module}/policy.hujson")
}
```

The provider reads its credentials from the environment:

| Variable | Value |
| --- | --- |
| `TAILSCALE_OAUTH_CLIENT_ID` | OAuth client ID with the `policy_file` scope |
| `TAILSCALE_OAUTH_CLIENT_SECRET` | Its secret |

Edits made in the Tailscale admin console are overwritten by the next apply.
Tailscale validates the policy and runs its `tests` before accepting it, so a
policy that fails a test fails the apply and leaves the live policy unchanged.

## Requirements

| Name | Version |
| --- | --- |
| OpenTofu/Terraform | >= 1.10.0 |
| tailscale/tailscale | ~> 0.30.0 |

## Inputs

| Name | Description | Type | Default | Required |
| --- | --- | --- | --- | --- |
| `policy` | Complete tailnet policy file in HuJSON. Replaces the live policy file. | `string` | n/a | yes |
| `reset_acl_on_destroy` | Reset the tailnet to Tailscale's default allow-all policy on destroy. | `bool` | `false` | no |

## Outputs

| Name | Description |
| --- | --- |
| `policy_id` | ID of the managed tailnet policy file. |
