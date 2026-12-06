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
# With kubernetes_token_source = "imds" (the default, for Ravion runners) the
# token comes from the runner VM's managed identity through the instance
# metadata service, so no kubelogin or Azure CLI is needed. With "azurecli",
# kubelogin gets it from the signed-in Azure CLI, for running locally.
provider "helm" {
  kubernetes = {
    host                   = local.kube_config.host
    cluster_ca_certificate = base64decode(local.kube_config.cluster_ca_certificate)
    token                  = var.kubernetes_token_source == "imds" ? local.imds_token : null
    exec = var.kubernetes_token_source == "azurecli" ? {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "kubelogin"
      args        = ["get-token", "--login", "azurecli", "--server-id", local.aks_server_app_id]
    } : null
  }
}
