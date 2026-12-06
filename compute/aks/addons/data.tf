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

# Microsoft Entra token for the AKS server application, issued to the runner
# VM's managed identity.
data "http" "kubernetes_token" {
  count = var.kubernetes_token_source == "imds" ? 1 : 0

  url = "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=${local.aks_server_app_id}&client_id=${data.azurerm_client_config.current.client_id}"

  request_headers = {
    Metadata = "true"
  }

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "The instance metadata service returned no token. kubernetes_token_source = \"imds\" works only on an Azure VM whose managed identity runs Terraform; use \"azurecli\" with kubelogin elsewhere."
    }
  }
}

# Vault behind the shared ClusterSecretStore.
data "azurerm_key_vault" "eso" {
  count = var.eso_enabled ? 1 : 0

  name                = local.eso_key_vault_name
  resource_group_name = local.eso_key_vault_resource_group_name
}
