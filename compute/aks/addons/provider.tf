# Authenticates from the environment: on a Ravion runner, the VM's
# user-assigned managed identity (ARM_USE_MSI, ARM_CLIENT_ID, ARM_TENANT_ID).
provider "azurerm" {
  subscription_id = var.azure_subscription_id
  features {}
}

# The cluster has local accounts disabled, so the Kubernetes API accepts only
# Microsoft Entra tokens for the AKS server application, authorized by Azure
# RBAC (the compute/aks module makes the runner cluster admin).
#
# Both token sources are exec credential plugins, so the token is fetched when
# Helm connects, during plan and again during the apply of a saved plan. With
# kubernetes_token_source = "imds" (the default, for Ravion runners) the token
# comes from the runner VM's managed identity through the instance metadata
# service, using only sh and curl; no kubelogin or Azure CLI is needed. With
# "azurecli", kubelogin gets it from the signed-in Azure CLI, for local runs.
provider "helm" {
  kubernetes = {
    host                   = local.kube_config.host
    cluster_ca_certificate = base64decode(local.kube_config.cluster_ca_certificate)
    exec = var.kubernetes_token_source == "imds" ? {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "sh"
      args        = ["-c", local.imds_token_script, "imds-token", local.aks_server_app_id, data.azurerm_client_config.current.client_id]
      } : {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "kubelogin"
      args        = ["get-token", "--login", "azurecli", "--server-id", local.aks_server_app_id]
    }
  }
}
