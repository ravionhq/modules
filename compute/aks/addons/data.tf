################################################################################
# Data Sources
################################################################################

# API server, CA, OIDC issuer and location of the existing cluster.
data "azurerm_kubernetes_cluster" "this" {
  name                = var.cluster_name
  resource_group_name = var.resource_group_name
}

# Tenant, and the client ID of the managed identity running Terraform.
data "azurerm_client_config" "current" {}

# Vault behind the shared ClusterSecretStore.
data "azurerm_key_vault" "eso" {
  count = var.eso_enabled ? 1 : 0

  name                = local.eso_key_vault_name
  resource_group_name = local.eso_key_vault_resource_group_name
}
