################################################################################
# Cluster
################################################################################

output "cluster_name" {
  description = "Name of the AKS cluster."
  value       = azurerm_kubernetes_cluster.this.name
}

output "cluster_id" {
  description = "Resource ID of the AKS cluster."
  value       = azurerm_kubernetes_cluster.this.id
}

output "resource_group_name" {
  description = "Resource group of the cluster."
  value       = local.resource_group_name
}

output "azure_subscription_id" {
  description = "Subscription the cluster runs in."
  value       = var.azure_subscription_id
}

output "location" {
  description = "Azure region of the cluster."
  value       = azurerm_kubernetes_cluster.this.location
}

output "tenant_id" {
  description = "Microsoft Entra ID tenant that authenticates the Kubernetes API."
  value       = data.azurerm_client_config.current.tenant_id
}

output "kubernetes_version" {
  description = "Current Kubernetes version of the control plane."
  value       = azurerm_kubernetes_cluster.this.current_kubernetes_version
}

output "fqdn" {
  description = "Public FQDN of the API server, or null for a private cluster."
  value       = var.private_cluster_enabled ? null : azurerm_kubernetes_cluster.this.fqdn
}

output "private_fqdn" {
  description = "Private FQDN of the API server, or null for a public cluster."
  value       = var.private_cluster_enabled ? azurerm_kubernetes_cluster.this.private_fqdn : null
}

output "private_cluster_enabled" {
  description = "Whether the API server has only a private endpoint."
  value       = var.private_cluster_enabled
}

output "oidc_issuer_url" {
  description = "OIDC issuer URL of the cluster, for federated identity credentials that let Kubernetes service accounts act as Microsoft Entra identities."
  value       = azurerm_kubernetes_cluster.this.oidc_issuer_url
}

output "internal_load_balancer_subnet_ids" {
  description = "Subnets besides the node subnet where the control plane identity may create private load balancer frontends."
  value       = var.internal_load_balancer_subnet_ids
}

output "node_resource_group" {
  description = "Resource group AKS manages for nodes, load balancers, and disks."
  value       = azurerm_kubernetes_cluster.this.node_resource_group
}

################################################################################
# Identities
################################################################################

output "control_plane_identity_id" {
  description = "Resource ID of the control plane's user-assigned identity."
  value       = azurerm_user_assigned_identity.control_plane.id
}

output "control_plane_identity_principal_id" {
  description = "Object ID of the control plane's user-assigned identity."
  value       = azurerm_user_assigned_identity.control_plane.principal_id
}

output "kubelet_identity_object_id" {
  description = "Object ID of the kubelet identity nodes pull images with, for granting AcrPull on other registries."
  value       = one(azurerm_kubernetes_cluster.this.kubelet_identity[*].object_id)
}

output "kubelet_identity_client_id" {
  description = "Client ID of the kubelet identity."
  value       = one(azurerm_kubernetes_cluster.this.kubelet_identity[*].client_id)
}

output "key_vault_secrets_provider_client_id" {
  description = "Client ID of the Key Vault secrets provider's identity, or null when the provider is off. Grant it Key Vault Secrets User to mount secrets without Workload Identity."
  value       = var.key_vault_secrets_provider_enabled ? one(azurerm_kubernetes_cluster.this.key_vault_secrets_provider[0].secret_identity[*].client_id) : null
}

################################################################################
# Nodes and logs
################################################################################

output "node_pool_names" {
  description = "Names of the node pools, keyed by pool key (system and each additional pool)."
  value = merge(
    { system = azurerm_kubernetes_cluster.this.default_node_pool[0].name },
    { for key, pool in azurerm_kubernetes_cluster_node_pool.this : key => pool.name },
  )
}

output "system_node_labels" {
  description = "Kubernetes labels on the system node pool."
  value       = local.system_node_labels
}

output "system_node_min_nodes" {
  description = "Minimum node count of the system node pool."
  value       = var.system_node_pool.min_nodes
}

output "log_analytics_workspace_id" {
  description = "Log Analytics workspace receiving the cluster's logs, or null when logging is off."
  value       = local.log_analytics_workspace_id
}
