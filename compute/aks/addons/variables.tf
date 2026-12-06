################################################################################
# Cluster
################################################################################

variable "cluster_name" {
  type        = string
  description = "Name of the existing AKS cluster to install the add-ons onto."

  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,38}[a-z0-9])?$", var.cluster_name))
    error_message = "The cluster_name must be 1-40 lowercase letters, numbers, and hyphens, as the compute/aks module allows."
  }
}

variable "resource_group_name" {
  type        = string
  description = "Resource group of the cluster. The External Secrets identity is created in it too."
}

variable "azure_subscription_id" {
  type        = string
  description = "ID of the Azure subscription the cluster runs in."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id))
    error_message = "The azure_subscription_id must be a subscription GUID."
  }
}

variable "kubernetes_token_source" {
  type        = string
  description = "Where the Kubernetes API token comes from: imds (the managed identity of the Azure VM running Terraform, as on Ravion runners) or azurecli (kubelogin with the signed-in Azure CLI, for local runs)."
  default     = "imds"

  validation {
    condition     = contains(["imds", "azurecli"], var.kubernetes_token_source)
    error_message = "The kubernetes_token_source must be imds or azurecli."
  }
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to the Azure resources the module creates, merged over ManagedBy and Module."
  default     = {}
}

################################################################################
# Add-on placement
################################################################################

variable "addon_placement_enabled" {
  type        = bool
  description = "Keep add-on pods off Spot nodes, prefer the system node pool, and tolerate CriticalAddonsOnly."
  default     = true
}

variable "system_node_labels" {
  type        = map(string)
  description = "Kubernetes labels of the system node pool, which add-on pods prefer. The compute/aks module labels it role=system."
  default     = { role = "system" }
}

################################################################################
# cert-manager
################################################################################

variable "cert_manager_enabled" {
  type        = bool
  description = "Install cert-manager, which issues and renews TLS certificates from Issuers such as Let's Encrypt."
  default     = false
}

variable "cert_manager_namespace" {
  type        = string
  description = "Namespace for cert-manager."
  default     = "cert-manager"
}

variable "cert_manager_chart_version" {
  type        = string
  description = "Version of the jetstack/cert-manager Helm chart."
  default     = "v1.21.2"
}

variable "cert_manager_helm_values" {
  type        = list(string)
  description = "Extra Helm values documents (YAML) for cert-manager, applied after the module's own."
  default     = []
}

################################################################################
# KEDA
################################################################################

variable "keda_enabled" {
  type        = bool
  description = "Install KEDA, which scales workloads on event sources such as Service Bus or Storage queue depth."
  default     = false
}

variable "keda_namespace" {
  type        = string
  description = "Namespace for KEDA."
  default     = "keda"
}

variable "keda_chart_version" {
  type        = string
  description = "Version of the kedacore/keda Helm chart."
  default     = "2.20.2"
}

variable "keda_helm_values" {
  type        = list(string)
  description = "Extra Helm values documents (YAML) for KEDA, applied after the module's own."
  default     = []
}

################################################################################
# External Secrets Operator
################################################################################

variable "eso_enabled" {
  type        = bool
  description = "Install the External Secrets Operator with read access to a Key Vault through Workload Identity."
  default     = false
}

variable "eso_namespace" {
  type        = string
  description = "Namespace for the External Secrets Operator."
  default     = "external-secrets"
}

variable "eso_service_account" {
  type        = string
  description = "Kubernetes service account of the External Secrets controller, which is federated with the Key Vault identity."
  default     = "external-secrets"
}

variable "eso_chart_version" {
  type        = string
  description = "Version of the external-secrets Helm chart."
  default     = "2.11.0"
}

variable "eso_key_vault_id" {
  type        = string
  description = "Resource ID of the Key Vault, in the cluster's subscription, the controller reads and the shared store points at. Required when eso_enabled. The vault must use Azure RBAC authorization."
  default     = null

  validation {
    condition     = !var.eso_enabled || var.eso_key_vault_id != null
    error_message = "Set eso_key_vault_id when eso_enabled is true."
  }

  validation {
    condition     = var.eso_key_vault_id == null || can(regex("(?i)^/subscriptions/${var.azure_subscription_id}/resourceGroups/[^/]+/providers/Microsoft\\.KeyVault/vaults/[^/]+$", coalesce(var.eso_key_vault_id, "-")))
    error_message = "The eso_key_vault_id must be the resource ID of a Key Vault in the cluster's subscription."
  }
}

variable "eso_secret_names" {
  type        = list(string)
  description = "Secrets in the vault the controller may read. Empty grants every secret in the vault."
  default     = []

  validation {
    condition     = alltrue([for secret in var.eso_secret_names : can(regex("^[0-9a-zA-Z-]{1,127}$", secret))])
    error_message = "Secret names must be 1-127 letters, numbers, and hyphens."
  }
}

variable "eso_allowed_namespaces" {
  type        = list(string)
  description = "Namespaces that may use the cluster secret store. Required when the store is created, because any pod in an allowed namespace can read any secret the controller can."
  default     = []
}

variable "eso_cluster_secret_store_creation_enabled" {
  type        = bool
  description = "Create a cluster-scoped Key Vault ClusterSecretStore for the allowed namespaces."
  default     = true
}

variable "eso_cluster_secret_store_name" {
  type        = string
  description = "Name of the cluster-scoped Key Vault store."
  default     = "ravion-azure"
}

variable "eso_helm_values" {
  type        = list(string)
  description = "Extra Helm values documents (YAML) for the External Secrets Operator, applied after the module's own."
  default     = []
}
