################################################################################
# Local Values
################################################################################

locals {
  default_tags = {
    ManagedBy = "terraform"
    Module    = "compute/aks/addons"
  }
  tags = merge(local.default_tags, var.tags)

  # Microsoft's fixed application ID for the AKS Microsoft Entra server, the
  # audience of every Kubernetes API token.
  aks_server_app_id = "6dae42f8-4368-4678-94ff-3960e28e3630"

  kube_config = data.azurerm_kubernetes_cluster.this.kube_config[0]
  imds_token  = var.kubernetes_token_source == "imds" ? sensitive(jsondecode(data.http.kubernetes_token[0].response_body).access_token) : null

  tenant_id = data.azurerm_client_config.current.tenant_id

  eso_key_vault_parts               = var.eso_key_vault_id == null ? [] : regex("(?i)/resourceGroups/([^/]+)/providers/Microsoft\\.KeyVault/vaults/([^/]+)$", var.eso_key_vault_id)
  eso_key_vault_resource_group_name = try(local.eso_key_vault_parts[0], null)
  eso_key_vault_name                = try(local.eso_key_vault_parts[1], null)

  eso_secret_scopes = toset([for secret in var.eso_secret_names : "${var.eso_key_vault_id}/secrets/${secret}"])

  eso_allowed_namespaces = sort(distinct(var.eso_allowed_namespaces))
}
