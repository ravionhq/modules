################################################################################
# Container registry
################################################################################

output "container_registry_id" {
  description = "Resource ID of the container registry (null if disabled)."
  value       = one(azurerm_container_registry.this[*].id)
}

output "container_registry_name" {
  description = "Name of the container registry, which `az acr login --name` and `az acr build --registry` take (null if disabled)."
  value       = one(azurerm_container_registry.this[*].name)
}

output "container_registry_login_server" {
  description = "Login server of the container registry, <name>.azurecr.io (null if disabled)."
  value       = one(azurerm_container_registry.this[*].login_server)
}

output "container_registry_repository_url" {
  description = "Image path the chart deploys, <login server>/<name> (null if disabled)."
  value       = var.container_registry_creation_enabled ? "${azurerm_container_registry.this[0].login_server}/${local.container_registry_repository}" : null
}

################################################################################
# Load balancer
################################################################################

output "load_balancer_public_ip_name" {
  description = "Name of the static public IP the chart's LoadBalancer Service uses (null unless load_balancer_scheme is external)."
  value       = var.load_balancer_scheme == "external" ? local.load_balancer_public_ip_name : null
}

output "load_balancer_resource_group_name" {
  description = "Resource group of that public IP, for the azure-load-balancer-resource-group annotation (null unless load_balancer_scheme is external)."
  value       = var.load_balancer_scheme == "external" ? var.resource_group_name : null
}

output "load_balancer_subnet_name" {
  description = "Subnet the internal frontend is placed in, for the azure-load-balancer-internal-subnet annotation (null unless internal with a subnet)."
  value       = local.load_balancer_subnet_name
}

output "load_balancer_private_ip_address" {
  description = "Static private IP of the internal frontend (null unless internal with an address)."
  value       = local.load_balancer_private_ip_address
}

output "load_balancer_address" {
  description = "IP address of the workload's load balancer frontend: the public IP, or the static private IP (null for a cluster-only workload, or an internal one without a static address)."
  value       = local.load_balancer_address
}

output "load_balancer_url" {
  description = "URL of the workload through its load balancer: the public IP's DNS name when it has one, otherwise the address; https when the port is 443 (null when the address is not known before deploy)."
  value       = local.load_balancer_url
}

output "load_balancer_source_cidr_blocks" {
  description = "Ranges load balancer traffic reaches pods from, sorted: the admitted client ranges (0.0.0.0/0 when unrestricted) and Azure's health probe address. The chart's NetworkPolicy admits them (empty for a cluster-only workload)."
  value       = local.load_balancer_source_cidr_blocks
}

################################################################################
# Service addresses
################################################################################

output "service_host" {
  description = "In-cluster DNS name of the workload's Kubernetes Service, <release_name>.<release_namespace>.svc.cluster.local (null unless kubernetes_service_enabled)."
  value       = local.service_host
}

output "service_port" {
  description = "Port the workload's Kubernetes Service listens on (null unless kubernetes_service_enabled)."
  value       = var.kubernetes_service_enabled ? var.container_port : null
}

output "service_url" {
  description = "In-cluster URL of the workload (null unless kubernetes_service_enabled)."
  value       = local.service_url
}

################################################################################
# Workload Identity
################################################################################

output "workload_identity_client_id" {
  description = "Client ID of the workload's managed identity. Annotate the release's Kubernetes service account with azure.workload.identity/client-id set to it (null unless roles are granted)."
  value       = one(azurerm_user_assigned_identity.workload[*].client_id)
}

output "workload_identity_principal_id" {
  description = "Object ID of the workload's managed identity, for granting it access to resources this stack does not manage (null unless roles are granted)."
  value       = one(azurerm_user_assigned_identity.workload[*].principal_id)
}

output "workload_identity_id" {
  description = "Resource ID of the workload's managed identity (null unless roles are granted)."
  value       = one(azurerm_user_assigned_identity.workload[*].id)
}

################################################################################
# General
################################################################################

output "azure_subscription_id" {
  description = "Subscription the resources are created in."
  value       = var.azure_subscription_id
}

output "location" {
  description = "Azure region the resources are created in."
  value       = var.location
}

output "resource_group_name" {
  description = "Resource group the resources are created in."
  value       = var.resource_group_name
}
