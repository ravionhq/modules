# Ravion GCP account module changelog

## 0.1.1

Report setup to `/gcp-accounts/terraform-callback` with the same API key.
If you set `callback_url` explicitly, remove it or use the new URL when upgrading.
No Google Cloud permissions change.

## 0.1.0

First preview release.

- Connect a Google Cloud project from Terraform or Cloud Shell using workload
  identity federation. Ravion uses short-lived credentials and needs no
  service account keys.
- Each connection has its own identity pool, service accounts and custom
  roles, so several connections can share a project.
- The core connection supports discovery, logs, metrics and secrets. Choose
  `sandboxes` for CI pipelines, GitHub runners and sandboxes. Add `terraform`
  for Terraform plan and apply steps. Both products are enabled by default.
- Set `RAVION_API_TOKEN` in the environment running `apply` to report the
  setup to Ravion. Terraform does not store the key in state.
