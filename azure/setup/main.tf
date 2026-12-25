# Ravion Azure subscription setup. See README.md.
#
# Everything Ravion may do in the subscription comes from catalog.gen.tf.json,
# which is generated from Ravion's purpose catalog: one user-assigned managed
# identity and one custom role per tier, and one federated identity credential
# per Ravion service that signs in as the tier. Do not edit that file: Ravion
# regenerates it from the catalog, which is also what Ravion checks the
# subscription against. Each tier and attached identity belongs to a product:
# core ones are always created, the others only for the products in
# var.products.

locals {
  setup_version  = trimspace(file("${path.module}/VERSION"))
  connection_id  = var.ravion_account_id
  subscription   = "/subscriptions/${var.subscription_id}"
  token_audience = "api://AzureADTokenExchange"
  # The resource group connection verification lists permissions on
  # (ravion-iam/azure.ResourceGroup).
  resource_group = "ravion"

  installed_products = setunion(["core"], var.products)
  sandboxes          = contains(var.products, "sandboxes")
  terraform          = contains(var.products, "terraform")

  tiers               = { for name, tier in local.ravion_catalog.tiers : name => tier if contains(local.installed_products, tier.product) }
  attached_identities = { for name, id in local.ravion_catalog.attached_identities : name => id if contains(local.installed_products, id.product) }

  # Tiers whose custom role holds at least one action: the tiers with
  # purposes.
  role_tiers = { for name, tier in local.tiers : name => tier if length(tier.actions) + length(tier.data_actions) > 0 }
  # A tier's actions are granted on the subscription, its data actions only on
  # the step-logs container (the catalog's data actions are all step log blob
  # operations, which purposegen enforces): a role with blob data actions on
  # the subscription would reach every blob in it.
  subscription_role_tiers = { for name, tier in local.role_tiers : name => tier if length(tier.actions) > 0 }
  step_log_role_tiers     = { for name, tier in local.role_tiers : name => tier if length(tier.data_actions) > 0 }
  # The step-logs container's Resource Manager id, the scope of the step log
  # roles (azureverify lists the tiers' permissions there).
  step_logs_scope = "${azurerm_storage_account.logs.id}/blobServices/default/containers/${azurerm_storage_container.step_logs.name}"

  # One federated identity credential per (tier, caller): a token for a tier
  # names it and the Ravion service in its subject, so it signs in as that
  # tier's identity only.
  federated_credentials = merge([
    for tier_name, tier in local.role_tiers : {
      for caller in tier.callers : "${tier_name}/${caller}" => {
        tier   = tier_name
        caller = caller
      }
    }
  ]...)

  # Managed Identity Operator for a tier on the attached identities its
  # purposes create VMs with (runner, sandbox-host). Never subscription-wide.
  assign_bindings = merge([
    for tier_name, tier in local.role_tiers : {
      for attached in tier.assign : "${tier_name}/${attached}" => {
        tier     = tier_name
        attached = attached
      }
    }
  ]...)

  identity_client_ids = merge(
    { for name, id in azurerm_user_assigned_identity.tier : name => id.client_id },
    { for name, id in azurerm_user_assigned_identity.attached : name => id.client_id },
  )
}

data "azurerm_subscription" "this" {
  subscription_id = var.subscription_id
}

resource "azurerm_resource_group" "ravion" {
  name     = local.resource_group
  location = var.location
  tags = {
    "ravion:connection" = local.connection_id
    "ravion:setup"      = local.setup_version
  }
}

# ---- Tier identities Ravion signs in as --------------------------------------

resource "azurerm_user_assigned_identity" "tier" {
  for_each = local.role_tiers

  name                = each.value.identity_name
  resource_group_name = azurerm_resource_group.ravion.name
  location            = azurerm_resource_group.ravion.location
  tags = {
    "ravion:tier" = each.key
  }
}

resource "azurerm_role_definition" "tier" {
  for_each = local.subscription_role_tiers

  name        = "ravion-${each.key}-${local.connection_id}"
  scope       = local.subscription
  description = "Ravion ${each.key} tier, setup ${local.setup_version}: ${each.value.description}"

  permissions {
    actions = each.value.actions
  }

  assignable_scopes = [local.subscription]
}

resource "azurerm_role_assignment" "tier" {
  for_each = local.subscription_role_tiers

  scope              = local.subscription
  role_definition_id = azurerm_role_definition.tier[each.key].role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.tier[each.key].principal_id
  principal_type     = "ServicePrincipal"
}

resource "azurerm_federated_identity_credential" "tier" {
  for_each = local.federated_credentials

  name                      = "ravion-${replace(each.value.caller, "/[^a-zA-Z0-9-]/", "-")}"
  user_assigned_identity_id = azurerm_user_assigned_identity.tier[each.value.tier].id
  audience                  = [local.token_audience]
  issuer                    = var.issuer_uri
  subject                   = "rvn:azure:${local.connection_id}:${each.value.tier}:${each.value.caller}"
}

# ---- Identities Ravion assigns to the VMs it creates --------------------------

resource "azurerm_user_assigned_identity" "attached" {
  for_each = local.attached_identities

  name                = each.value.identity_name
  resource_group_name = azurerm_resource_group.ravion.name
  location            = azurerm_resource_group.ravion.location
  tags = {
    "ravion:attached" = each.key
  }
}

# Terraform steps run as ravion-runner, so only the terraform product gives it
# subscription roles. With sandboxes alone, steps run without any.
resource "azurerm_role_assignment" "runner" {
  for_each = local.terraform ? toset(var.runner_roles) : toset([])

  scope                = local.subscription
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.attached["runner"].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "sandbox_host" {
  for_each = local.sandboxes ? toset(var.sandbox_host_roles) : toset([])

  scope                = local.subscription
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.attached["sandbox-host"].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "assign" {
  for_each = local.assign_bindings

  scope                = azurerm_user_assigned_identity.attached[each.value.attached].id
  role_definition_name = "Managed Identity Operator"
  principal_id         = azurerm_user_assigned_identity.tier[each.value.tier].principal_id
  principal_type       = "ServicePrincipal"
}

# ---- Step log storage ---------------------------------------------------------

# Azure runner VMs hold no credentials for logs: Ravion writes each step's
# output to an append blob (<step execution id>.log) in this account's
# step-logs container and reads it back for the logs view. The name is derived
# from the subscription so Ravion needs no record of it
# (shared-go/adapters/azure/azurelogs.AccountName). Access is Entra ID only,
# through the read and ops tiers' step log roles on the container.
resource "azurerm_storage_account" "logs" {
  name                            = "rvnlogs${substr(sha256(lower(var.subscription_id)), 0, 17)}"
  resource_group_name             = azurerm_resource_group.ravion.name
  location                        = azurerm_resource_group.ravion.location
  account_kind                    = "StorageV2"
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  tags = {
    "ravion:connection" = local.connection_id
    "ravion:setup"      = local.setup_version
  }
}

resource "azurerm_storage_container" "step_logs" {
  name                  = "step-logs"
  storage_account_id    = azurerm_storage_account.logs.id
  container_access_type = "private"
}

# Step logs are kept as long as Ravion keeps AWS runner logs in CloudWatch.
resource "azurerm_storage_management_policy" "logs" {
  storage_account_id = azurerm_storage_account.logs.id

  rule {
    name    = "expire-step-logs"
    enabled = true
    filters {
      blob_types   = ["appendBlob"]
      prefix_match = ["step-logs/"]
    }
    actions {
      base_blob {
        delete_after_days_since_modification_greater_than = 30
      }
    }
  }
}

# A tier's data actions, granted on the step-logs container only. Custom
# roles cannot be assignable at a single resource, so the role is assignable
# in the ravion resource group and assigned on the container.
resource "azurerm_role_definition" "step_logs" {
  for_each = local.step_log_role_tiers

  name        = "ravion-${each.key}-step-logs-${local.connection_id}"
  scope       = local.subscription
  description = "Ravion ${each.key} tier, setup ${local.setup_version}: step log blobs in the step-logs container."

  permissions {
    data_actions = each.value.data_actions
  }

  assignable_scopes = [azurerm_resource_group.ravion.id]
}

resource "azurerm_role_assignment" "step_logs" {
  for_each = local.step_log_role_tiers

  scope              = local.step_logs_scope
  role_definition_id = azurerm_role_definition.step_logs[each.key].role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.tier[each.key].principal_id
  principal_type     = "ServicePrincipal"
}

# ---- Report the setup to Ravion ----------------------------------------------

locals {
  callback_body = jsonencode({
    ravion_account_id   = local.connection_id
    tenant_id           = data.azurerm_subscription.this.tenant_id
    subscription_id     = var.subscription_id
    identity_client_ids = local.identity_client_ids
    issuer_uri          = var.issuer_uri
    setup_version       = local.setup_version
    products            = sort(tolist(var.products))
  })
}

# Runs again whenever the reported setup changes. Ravion then verifies the
# connection itself (sign-in and permissions per tier) before marking it
# connected; role assignments can take a few minutes to propagate, and Ravion
# retries verification.
resource "terraform_data" "callback" {
  count = var.send_callback ? 1 : 0

  triggers_replace = [local.callback_body]

  provisioner "local-exec" {
    command = "curl --fail-with-body --silent --show-error --retry 5 --retry-all-errors --retry-delay 5 -X POST \"$RAVION_CALLBACK_URL\" -H \"Authorization: Bearer $RAVION_ONBOARDING_TOKEN\" -H 'Content-Type: application/json' --data \"$RAVION_CALLBACK_BODY\""
    environment = {
      RAVION_CALLBACK_URL     = var.callback_url
      RAVION_CALLBACK_BODY    = local.callback_body
      RAVION_ONBOARDING_TOKEN = var.onboarding_token
    }
  }

  depends_on = [
    azurerm_role_assignment.tier,
    azurerm_role_assignment.step_logs,
    azurerm_federated_identity_credential.tier,
    azurerm_role_assignment.assign,
    azurerm_role_assignment.runner,
    azurerm_role_assignment.sandbox_host,
  ]
}
