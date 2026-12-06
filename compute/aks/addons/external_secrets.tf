################################################################################
# External Secrets Operator
#
# Workloads reference a Key Vault secret by name, and ESO materializes it into
# a Kubernetes Secret in the workload's namespace. Secret values never pass
# through Ravion, Helm values, or release history.
#
# The controller's Kubernetes service account is federated with a
# user-assigned identity created for this cluster through Workload Identity:
# Microsoft Entra ID accepts only tokens from this cluster's OIDC issuer for
# that service account, so no client secret exists. The identity holds the
# Key Vault grants.
################################################################################

resource "azurerm_user_assigned_identity" "external_secrets" {
  count = var.eso_enabled ? 1 : 0

  name                = "${var.cluster_name}-external-secrets"
  resource_group_name = var.resource_group_name
  location            = data.azurerm_kubernetes_cluster.this.location
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "external_secrets" {
  count = var.eso_enabled ? 1 : 0

  name                      = "${var.cluster_name}-${var.eso_namespace}-${var.eso_service_account}"
  user_assigned_identity_id = azurerm_user_assigned_identity.external_secrets[0].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = data.azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject                   = "system:serviceaccount:${var.eso_namespace}:${var.eso_service_account}"
}

# Every secret in the vault, unless eso_secret_names narrows it.
resource "azurerm_role_assignment" "external_secrets_vault" {
  count = var.eso_enabled && length(var.eso_secret_names) == 0 ? 1 : 0

  scope                = var.eso_key_vault_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.external_secrets[0].principal_id
  principal_type       = "ServicePrincipal"

  # Access policy vaults ignore role assignments, so the store would fail
  # with access denied after a successful apply.
  lifecycle {
    precondition {
      condition     = data.azurerm_key_vault.eso[0].rbac_authorization_enabled
      error_message = "The External Secrets Key Vault must use Azure RBAC authorization (rbac_authorization_enabled); access policy vaults ignore the role assignment this module creates."
    }
  }
}

resource "azurerm_role_assignment" "external_secrets_secret" {
  for_each = var.eso_enabled ? local.eso_secret_scopes : toset([])

  scope                = each.value
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.external_secrets[0].principal_id
  principal_type       = "ServicePrincipal"

  lifecycle {
    precondition {
      condition     = data.azurerm_key_vault.eso[0].rbac_authorization_enabled
      error_message = "The External Secrets Key Vault must use Azure RBAC authorization (rbac_authorization_enabled); access policy vaults ignore the role assignment this module creates."
    }
  }
}

resource "helm_release" "external_secrets" {
  count = var.eso_enabled ? 1 : 0

  name       = "external-secrets"
  namespace  = var.eso_namespace
  repository = "https://charts.external-secrets.io"
  chart      = "external-secrets"
  version    = var.eso_chart_version

  create_namespace = true
  upgrade_install  = true

  values = concat(
    [yamlencode({
      installCRDs = true
      # The name must match the federated credential's subject above, and the
      # annotations name the identity the store exchanges its token for.
      serviceAccount = {
        create = true
        name   = var.eso_service_account
        annotations = {
          "azure.workload.identity/client-id" = azurerm_user_assigned_identity.external_secrets[0].client_id
          "azure.workload.identity/tenant-id" = local.tenant_id
        }
      }
    })],
    # The controller, its webhook and its cert controller are three Deployments.
    var.addon_placement_enabled ? [yamlencode(merge(local.addon_pod_placement, {
      webhook        = local.addon_pod_placement
      certController = local.addon_pod_placement
    }))] : [],
    var.eso_helm_values,
  )

  depends_on = [
    azurerm_federated_identity_credential.external_secrets,
    azurerm_role_assignment.external_secrets_vault,
    azurerm_role_assignment.external_secrets_secret,
  ]
}

################################################################################
# ClusterSecretStore
#
# Delivered as a local chart because the Helm provider is the only Kubernetes
# access this stack has, and because ClusterSecretStore is a CRD kind that
# cannot be applied until the operator release above has installed its CRDs
# and its validating webhook is serving.
################################################################################

resource "helm_release" "external_secrets_store" {
  count = var.eso_enabled && var.eso_cluster_secret_store_creation_enabled ? 1 : 0

  name      = "external-secrets-store"
  namespace = var.eso_namespace
  chart     = "${path.module}/charts/external-secrets-resources"
  # Pinned so a Chart.yaml bump shows in the plan.
  version = yamldecode(file("${path.module}/charts/external-secrets-resources/Chart.yaml")).version

  upgrade_install = true

  values = [yamlencode({
    name              = var.eso_cluster_secret_store_name
    vaultUrl          = data.azurerm_key_vault.eso[0].vault_uri
    tenantId          = local.tenant_id
    serviceAccount    = { name = var.eso_service_account, namespace = var.eso_namespace }
    allowedNamespaces = local.eso_allowed_namespaces
  })]

  # An unconditioned ClusterSecretStore is usable from every namespace, so any
  # principal that can create pods could read every secret the controller can.
  lifecycle {
    precondition {
      condition     = length(local.eso_allowed_namespaces) > 0
      error_message = "The External Secrets cluster store would be usable from every namespace. Set eso_allowed_namespaces to the namespaces that may read secrets, or set eso_cluster_secret_store_creation_enabled = false and create your own stores."
    }
  }

  depends_on = [helm_release.external_secrets]
}
