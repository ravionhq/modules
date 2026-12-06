################################################################################
# Workload Identity
#
# The workload's Azure identity, the AKS analogue of an EKS Pod Identity role
# and of GKE's per-stack Google service account: a user-assigned managed
# identity owned by this stack, with a federated identity credential that
# trusts the release's Kubernetes service account as issued by this cluster's
# OIDC issuer. The chart annotates the Kubernetes service account with
# azure.workload.identity/client-id = the client_id output and labels the pods
# azure.workload.identity/use, and the AKS Workload Identity webhook gives
# them a projected token Azure SDKs exchange for Microsoft Entra tokens. No
# secret is created.
#
# Each stack owns its own identity, named with a hash of where the Kubernetes
# service account lives: two stacks only share one when they target the same
# service account on the same cluster, which is already the same release, so
# destroying one stack never revokes another's access.
################################################################################

locals {
  workload_identity_enabled              = length(var.workload_identity_role_assignments) > 0
  workload_identity_service_account_name = coalesce(var.workload_identity_service_account_name, var.release_name, var.name)

  workload_identity_hash = substr(sha256(join("/", [
    var.azure_subscription_id,
    var.resource_group_name,
    coalesce(var.cluster_name, "-"),
    coalesce(var.release_namespace, "-"),
    local.workload_identity_service_account_name,
  ])), 0, 6)

  workload_identity_name = "id-${var.name}-${local.workload_identity_hash}"

  workload_identity_role_assignments = {
    for assignment in var.workload_identity_role_assignments :
    "${assignment.role}|${assignment.scope}" => assignment
  }
}

resource "azurerm_user_assigned_identity" "workload" {
  count = local.workload_identity_enabled ? 1 : 0

  name                = local.workload_identity_name
  resource_group_name = var.resource_group_name
  location            = var.location
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "workload" {
  count = local.workload_identity_enabled ? 1 : 0

  name                      = "aks-${local.workload_identity_hash}"
  user_assigned_identity_id = azurerm_user_assigned_identity.workload[0].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = var.oidc_issuer_url
  subject                   = "system:serviceaccount:${var.release_namespace}:${local.workload_identity_service_account_name}"
}

# A role is a built-in or custom role name, or a role definition resource ID.
resource "azurerm_role_assignment" "workload" {
  for_each = local.workload_identity_enabled ? local.workload_identity_role_assignments : {}

  scope                = each.value.scope
  role_definition_name = startswith(each.value.role, "/") ? null : each.value.role
  role_definition_id   = startswith(each.value.role, "/") ? each.value.role : null
  principal_id         = azurerm_user_assigned_identity.workload[0].principal_id
  principal_type       = "ServicePrincipal"
}
