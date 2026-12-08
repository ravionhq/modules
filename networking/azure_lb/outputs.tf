output "azure_subscription_id" {
  description = "The Azure subscription ID."
  value       = var.azure_subscription_id
}

output "location" {
  description = "The Azure region of the load balancer."
  value       = azurerm_resource_group.this.location
}

output "resource_group_name" {
  description = "Name of the resource group that holds the load balancer."
  value       = azurerm_resource_group.this.name
}

output "ip_address" {
  description = "IP address clients connect to."
  value       = var.internal_load_balancer_enabled ? one(azurerm_lb.this.frontend_ip_configuration).private_ip_address : (local.public_ip_creation_enabled ? azurerm_public_ip.this[0].ip_address : data.azurerm_public_ip.existing[0].ip_address)
}

output "public_ip_id" {
  description = "ID of the public IP address of a public load balancer (null for an internal one)."
  value       = var.internal_load_balancer_enabled ? null : local.public_ip_id
}

output "load_balancer_id" {
  description = "ID of the load balancer."
  value       = azurerm_lb.this.id
}

output "frontend_ip_configuration_name" {
  description = "Name of the frontend IP configuration."
  value       = local.frontend_name
}

output "backend_address_pool_id" {
  description = "ID of the backend pool. Join VM network interfaces or scale sets to it."
  value       = azurerm_lb_backend_address_pool.this.id
}

output "health_probe_id" {
  description = "ID of the health probe."
  value       = azurerm_lb_probe.this.id
}

output "rule_ids" {
  description = "Map of frontend port (or ha-ports) to load-balancing rule ID."
  value       = { for key, rule in azurerm_lb_rule.this : key => rule.id }
}

output "security_rule_names" {
  description = "Names of the NSG rules created for health probes and clients."
  value       = concat(azurerm_network_security_rule.health_probe[*].name, azurerm_network_security_rule.clients[*].name)
}
