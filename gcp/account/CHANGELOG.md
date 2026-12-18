# Ravion GCP account module — changelog

Customer-facing. Each entry says what Ravion can do in the project after
running that version, in plain words. The newest version is at the top and
must match `VERSION`.

## 2.0.0

- **Breaking change:** the setup now reports to Ravion with your personal or service-account API
  key. Remove the old onboarding argument and set `RAVION_API_TOKEN` in the
  environment running `apply`. The key is not stored in Terraform state.
- Reports go only to Ravion's API or the same callback path on loopback for
  local development. This release changes no Google Cloud permissions.

## 1.3.0

- Several Ravion connections can share one Google Cloud project. Each
  connection's service accounts and custom roles are named after it:
  `ravion-read-<suffix>` and `ravion_read_<suffix>`, where the suffix is the
  first 8 hex digits of the SHA-256 of the connection id. Its workload
  identity pool is `ravion-<suffix>-<random>`, with a random part chosen once
  per install, so reinstalling after removing the setup never reuses a pool id
  Google still blocks. Running 1.3.0 over 1.2.0 replaces the pool, service
  accounts and custom roles with ones under the new names.

## 1.2.0

- The module is published as `rvn-gcp-account` (tag
  `rvn-gcp-account@<version>`, directory `gcp/account`), and Ravion's setup
  command installs it into `~/ravion-gcp-account/<connection id>` in Cloud
  Shell. An install that 1.0.0 left in `~/ravion-gcp-setup/<connection id>`
  moves there, with its Terraform state and your own files.
- You choose the Ravion products the setup prepares the project for
  (`products`): `sandboxes` (CI pipelines, GitHub runners and sandboxes) and
  `terraform` (Terraform plan and apply steps, which need `sandboxes`). The
  core connection (discovery, logs, metrics, secrets: the `read` and `ops`
  service accounts) is always set up. Without `sandboxes`, the setup creates
  no `ravion-compute`, `ravion-sandbox`, `ravion-runner` or
  `ravion-sandbox-host` service accounts; without `terraform`, no
  `ravion-deploy` service account, and `ravion-runner` gets no project roles
  (`runner_sa_roles`). Removing a product from a setup removes what it created
  for that product. The setup reports the products it installed to Ravion.
- Sandbox hosts (`ravion-sandbox-host`) may mint short-lived `ravion-runner`
  tokens for the steps they run (`roles/iam.serviceAccountTokenCreator` on
  `ravion-runner` only).
- Custom roles wait for the APIs the setup enables, so the first apply no
  longer fails in a project where the IAM API was off, and the setup reports
  to Ravion only after every grant above is in place.

## 1.0.0

First release.

- Lets Ravion sign in to the project with workload identity federation from
  `https://oidc.ravion.com`. No service account keys are created or shared.
- Creates five service accounts Ravion impersonates, one per kind of work:
  `ravion-read` (inventory, logs, metrics, images), `ravion-ops` (secrets,
  log/metric writes, artifact uploads), `ravion-compute` (runner VMs),
  `ravion-sandbox` (sandbox hosts, their buckets and firewall rules) and
  `ravion-deploy` (preparing the project for Terraform runs). Each holds a
  custom role `ravion_<tier>` with only the permissions listed in
  `catalog.gen.tf.json`.
- Creates `ravion-runner`, the identity of the VMs that run your pipelines and
  Terraform (`roles/editor` by default, set with `runner_sa_roles`), and
  `ravion-sandbox-host`, the identity of sandbox hosts.
- Enables the APIs Ravion calls.
