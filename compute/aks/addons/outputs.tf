output "cluster_name" {
  description = "Name of the AKS cluster the add-ons are installed onto."
  value       = var.cluster_name
}

output "cert_manager_namespace" {
  description = "Namespace of cert-manager, or null when it is not installed."
  value       = var.cert_manager_enabled ? var.cert_manager_namespace : null
}

output "keda_namespace" {
  description = "Namespace of KEDA, or null when it is not installed."
  value       = var.keda_enabled ? var.keda_namespace : null
}

output "eso_namespace" {
  description = "Namespace of the External Secrets Operator, or null when it is not installed."
  value       = var.eso_enabled ? var.eso_namespace : null
}

output "eso_cluster_secret_store_name" {
  description = "Name of the Key Vault ClusterSecretStore, or null when it is not created."
  value       = var.eso_enabled && var.eso_cluster_secret_store_creation_enabled ? var.eso_cluster_secret_store_name : null
}

output "eso_identity_client_id" {
  description = "Client ID of the managed identity the External Secrets controller acts as. Null when the operator is not installed."
  value       = var.eso_enabled ? azurerm_user_assigned_identity.external_secrets[0].client_id : null
}

output "eso_identity_principal_id" {
  description = "Object ID of the managed identity the External Secrets controller acts as, for granting it Key Vault Secrets User on other vaults. Null when the operator is not installed."
  value       = var.eso_enabled ? azurerm_user_assigned_identity.external_secrets[0].principal_id : null
}
