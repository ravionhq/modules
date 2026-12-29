# Ravion GCP account module (rvn-gcp-account). See README.md.
#
# Everything Ravion may do in the project comes from catalog.gen.tf.json,
# which is generated from Ravion's purpose catalog: one service account and one
# custom role per tier, and per-purpose impersonation bindings. Do not edit
# that file: Ravion regenerates it from the catalog, which is also what Ravion
# checks the project against. Each tier and attached service account belongs
# to a product: core ones are always created, the others only for the
# products in var.products.
#
# Several Ravion connections can share a project: every service account,
# custom role and pool a connection creates is named after it.

locals {
  setup_version = trimspace(file("${path.module}/VERSION"))
  connection_id = var.ravion_account_id
  provider_id   = coalesce(var.provider_id, substr("ravion-${replace(lower(trimprefix(var.ravion_account_id, "gcpact_")), "/[^a-z0-9-]/", "")}", 0, 32))

  # Ends the names of the service accounts and custom roles this connection
  # creates (ravion-read-<suffix>, ravion_read_<suffix>): the first 8 hex
  # digits of the connection id's SHA-256, short enough for Google's 30
  # character service account ids. Ravion derives the same names.
  connection_suffix = substr(sha256(var.ravion_account_id), 0, 8)

  # The pool also carries random_id.pool, made once per install: Google keeps
  # a deleted pool's id for 30 days, so reinstalling after a destroy needs a
  # new one. Deleted service account and custom role ids can be reused.
  pool_id = coalesce(var.pool_id, "ravion-${local.connection_suffix}-${random_id.pool.hex}")

  # Products this setup installs: core always, and the ones chosen.
  installed_products = setunion(["core"], var.products)
  sandboxes          = contains(var.products, "sandboxes")
  terraform          = contains(var.products, "terraform")

  # Tier and attached service accounts of the installed products.
  tiers                     = { for name, tier in local.ravion_catalog.tiers : name => tier if contains(local.installed_products, tier.product) }
  attached_service_accounts = { for name, sa in local.ravion_catalog.attached_service_accounts : name => sa if contains(local.installed_products, sa.product) }

  # Tiers whose custom role holds at least one permission.
  role_tiers = { for name, tier in local.tiers : name => tier if length(tier.permissions) > 0 }

  # One impersonation binding per (tier, purpose): a token for purpose P can
  # only impersonate the service account of P's tier.
  purpose_bindings = {
    for purpose, p in local.ravion_catalog.purposes : purpose => {
      tier    = p.tier
      purpose = purpose
    } if contains(keys(local.tiers), p.tier)
  }

  # roles/iam.serviceAccountUser for a tier on the attached service accounts
  # its purposes create VMs with (runner, sandbox-host). Never project-wide.
  # The catalog keeps a tier and the accounts it acts as in one product.
  act_as_bindings = merge([
    for tier_name, tier in local.tiers : {
      for attached in tier.act_as : "${tier_name}/${attached}" => {
        tier     = tier_name
        attached = attached
      }
    }
  ]...)

  caller_list = join(", ", [for c in var.allowed_callers : "'${c}'"])
}

data "google_project" "this" {
  project_id = var.project_id
}

resource "google_project_service" "apis" {
  for_each = var.enable_apis ? toset(var.apis) : toset([])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

# ---- Workload identity federation -------------------------------------------

resource "random_id" "pool" {
  byte_length = 2
}

resource "google_iam_workload_identity_pool" "ravion" {
  project                   = var.project_id
  workload_identity_pool_id = local.pool_id
  display_name              = "Ravion ${local.connection_suffix}"
  description               = "Ravion (${local.connection_id}), setup ${local.setup_version}"

  depends_on = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool_provider" "ravion" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.ravion.workload_identity_pool_id
  workload_identity_pool_provider_id = local.provider_id
  display_name                       = "Ravion OIDC"
  description                        = "Tokens from ${var.issuer_uri} for Ravion connection ${local.connection_id}"

  # Ravion is a multi-tenant issuer: the condition only admits tokens minted
  # for this connection, with a subject consistent with its purpose claim,
  # from the Ravion services listed in allowed_callers.
  attribute_condition = join(" && ", [
    "assertion['rvn:connection'] == '${local.connection_id}'",
    "assertion.sub == 'rvn:gcp:${local.connection_id}:purpose:' + assertion['rvn:purpose']",
    "assertion['rvn:caller_service'] in [${local.caller_list}]",
  ])

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.connection" = "assertion['rvn:connection']"
    "attribute.purpose"    = "assertion['rvn:purpose']"
    "attribute.caller"     = "assertion['rvn:caller_service']"
  }

  oidc {
    issuer_uri = var.issuer_uri
    # No allowed_audiences: tokens must then carry this provider's full
    # resource name as aud, which Ravion sets per connection.
  }
}

# ---- Tier service accounts Ravion impersonates -------------------------------

resource "google_service_account" "tier" {
  for_each = local.tiers

  project      = var.project_id
  account_id   = "${each.value.account_id}-${local.connection_suffix}"
  display_name = "Ravion ${each.key} (${local.connection_id})"
  description  = each.value.description

  depends_on = [google_project_service.apis]
}

resource "google_project_iam_custom_role" "tier" {
  for_each = local.role_tiers

  project     = var.project_id
  role_id     = "ravion_${each.key}_${local.connection_suffix}"
  title       = "Ravion ${each.key} (${local.connection_id})"
  description = "Ravion ${each.key} tier, setup ${local.setup_version}: ${each.value.description}"
  stage       = "GA"
  permissions = each.value.permissions

  depends_on = [google_project_service.apis]
}

resource "google_project_iam_member" "tier" {
  for_each = local.role_tiers

  project = var.project_id
  role    = google_project_iam_custom_role.tier[each.key].id
  member  = "serviceAccount:${google_service_account.tier[each.key].email}"
}

resource "google_service_account_iam_member" "workload_identity_user" {
  for_each = local.purpose_bindings

  service_account_id = google_service_account.tier[each.value.tier].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.ravion.name}/attribute.purpose/${each.value.purpose}"
}

# ---- Service accounts Ravion attaches to the VMs it creates -------------------

resource "google_service_account" "attached" {
  for_each = local.attached_service_accounts

  project      = var.project_id
  account_id   = "${each.value.account_id}-${local.connection_suffix}"
  display_name = "Ravion ${each.key} (${local.connection_id})"
  description  = each.value.description

  depends_on = [google_project_service.apis]
}

# Terraform steps run as ravion-runner, so only the terraform product gives it
# project roles. With sandboxes alone, steps run without any.
resource "google_project_iam_member" "runner" {
  for_each = local.terraform ? toset(var.runner_sa_roles) : toset([])

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.attached["runner"].email}"
}

resource "google_project_iam_member" "sandbox_host" {
  for_each = local.sandboxes ? toset(var.sandbox_host_sa_roles) : toset([])

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.attached["sandbox-host"].email}"
}

# Sandbox hosts mint their guests' credentials by impersonating ravion-runner
# (the step and session identity), so the host account may create its tokens.
resource "google_service_account_iam_member" "sandbox_host_impersonates_runner" {
  count = local.sandboxes ? 1 : 0

  service_account_id = google_service_account.attached["runner"].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "serviceAccount:${google_service_account.attached["sandbox-host"].email}"
}

resource "google_service_account_iam_member" "act_as" {
  for_each = local.act_as_bindings

  service_account_id = google_service_account.attached[each.value.attached].name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.tier[each.value.tier].email}"
}

# ---- Report the setup to Ravion ----------------------------------------------

locals {
  callback_body = jsonencode({
    ravion_account_id          = local.connection_id
    project_id                 = var.project_id
    project_number             = data.google_project.this.number
    workload_identity_provider = google_iam_workload_identity_pool_provider.ravion.name
    pool_id                    = google_iam_workload_identity_pool.ravion.workload_identity_pool_id
    provider_id                = google_iam_workload_identity_pool_provider.ravion.workload_identity_pool_provider_id
    issuer_uri                 = var.issuer_uri
    service_accounts           = { for name, sa in google_service_account.tier : name => sa.email }
    attached_service_accounts  = { for name, sa in google_service_account.attached : name => sa.email }
    setup_version              = local.setup_version
    products                   = sort(tolist(var.products))
  })
}

# Runs again whenever the reported setup changes (an upgrade to a new VERSION,
# a re-created provider or service account). Ravion then verifies the
# connection itself (token exchange and testIamPermissions per tier) before
# marking it connected; IAM changes can take a few minutes to propagate, and
# Ravion retries verification.
resource "terraform_data" "callback" {
  count = var.send_callback ? 1 : 0

  triggers_replace = [local.callback_body, var.callback_url]

  provisioner "local-exec" {
    # Only the shell reads the key. Pass the header on stdin, not in argv,
    # and never print the response (even an error could echo the header).
    command = <<-EOT
      set +x
      case "$RAVION_API_TOKEN" in
        ''|*[[:space:]]*) echo 'Set RAVION_API_TOKEN to a Ravion API key before applying.' >&2; exit 1 ;;
      esac
      status=$(curl --disable --no-location --globoff --noproxy localhost,127.0.0.1 \
        --silent --fail --output /dev/null --write-out '%%{http_code}' \
        --connect-timeout 10 --max-time 20 --retry-max-time 40 --retry 5 --retry-all-errors --retry-delay 5 \
        --header @- --header 'Content-Type: application/json' --data-raw "$RAVION_CALLBACK_BODY" "$RAVION_CALLBACK_URL" <<HEADERS
      Authorization: Bearer $RAVION_API_TOKEN
      HEADERS
      ) && case "$status" in 2??) exit 0 ;; esac
      echo "Ravion GCP callback failed (HTTP $status). Check connectivity and RAVION_API_TOKEN." >&2
      exit 1
    EOT
    environment = {
      RAVION_CALLBACK_URL  = var.callback_url
      RAVION_CALLBACK_BODY = local.callback_body
    }
  }

  depends_on = [
    google_project_iam_member.tier,
    google_service_account_iam_member.workload_identity_user,
    google_service_account_iam_member.act_as,
    google_project_iam_member.runner,
    google_project_iam_member.sandbox_host,
    google_service_account_iam_member.sandbox_host_impersonates_runner,
  ]
}
