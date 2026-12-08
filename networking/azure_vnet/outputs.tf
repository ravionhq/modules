################################################################################
# Subscription, region & resource group
################################################################################

output "azure_subscription_id" {
  description = "The Azure subscription ID where the network is deployed."
  value       = var.azure_subscription_id
}

output "location" {
  description = "The Azure region of the network."
  value       = azurerm_resource_group.this.location
}

output "resource_group_name" {
  description = "Name of the resource group that holds the network."
  value       = azurerm_resource_group.this.name
}

output "resource_group_id" {
  description = "ID of the resource group that holds the network."
  value       = azurerm_resource_group.this.id
}

################################################################################
# Virtual network
################################################################################

output "vnet_id" {
  description = "The resource ID of the virtual network."
  value       = azurerm_virtual_network.this.id
}

output "vnet_name" {
  description = "The name of the virtual network."
  value       = azurerm_virtual_network.this.name
}

output "vnet_cidr" {
  description = "The address space of the virtual network."
  value       = var.vnet_cidr
}

################################################################################
# Subnets
################################################################################

output "private_subnet_id" {
  description = "ID of the private subnet, for AKS nodes and VMs without public IP addresses."
  value       = azurerm_subnet.this["private"].id
}

output "private_subnet_name" {
  description = "Name of the private subnet."
  value       = azurerm_subnet.this["private"].name
}

output "private_subnet_cidr" {
  description = "Address range of the private subnet."
  value       = local.subnet_cidrs["private"]
}

output "public_subnet_id" {
  description = "ID of the public subnet (null when not created)."
  value       = var.public_subnet_enabled ? azurerm_subnet.this["public"].id : null
}

output "public_subnet_name" {
  description = "Name of the public subnet (null when not created)."
  value       = var.public_subnet_enabled ? azurerm_subnet.this["public"].name : null
}

output "public_subnet_cidr" {
  description = "Address range of the public subnet (null when not created)."
  value       = var.public_subnet_enabled ? local.subnet_cidrs["public"] : null
}

output "database_subnet_id" {
  description = "ID of the database subnet, delegated to Azure Database flexible servers (null when not created)."
  value       = var.database_subnet_enabled ? azurerm_subnet.this["database"].id : null
}

output "database_subnet_name" {
  description = "Name of the database subnet (null when not created)."
  value       = var.database_subnet_enabled ? azurerm_subnet.this["database"].name : null
}

output "database_subnet_cidr" {
  description = "Address range of the database subnet (null when not created)."
  value       = var.database_subnet_enabled ? local.subnet_cidrs["database"] : null
}

output "private_endpoints_subnet_id" {
  description = "ID of the subnet for private endpoints (null when private endpoints are disabled)."
  value       = var.private_endpoints_enabled ? azurerm_subnet.this["private-endpoints"].id : null
}

output "private_endpoints_subnet_name" {
  description = "Name of the subnet for private endpoints (null when private endpoints are disabled)."
  value       = var.private_endpoints_enabled ? azurerm_subnet.this["private-endpoints"].name : null
}

output "private_endpoints_subnet_cidr" {
  description = "Address range of the subnet for private endpoints (null when private endpoints are disabled)."
  value       = var.private_endpoints_enabled ? local.subnet_cidrs["private-endpoints"] : null
}

output "subnet_ids" {
  description = "Map of subnet tier (public, private, database, private-endpoints) to subnet ID, for the tiers that exist."
  value       = { for tier, subnet in azurerm_subnet.this : tier => subnet.id }
}

output "subnet_names" {
  description = "Map of subnet tier to subnet name."
  value       = { for tier, subnet in azurerm_subnet.this : tier => subnet.name }
}

output "subnet_cidrs" {
  description = "Map of subnet tier to address range."
  value       = { for tier, subnet in local.subnets : tier => subnet.cidr }
}

################################################################################
# Network security
################################################################################

output "network_security_group_ids" {
  description = "Map of subnet tier to the ID of the subnet's network security group."
  value       = { for tier, nsg in azurerm_network_security_group.this : tier => nsg.id }
}

output "network_security_group_names" {
  description = "Map of subnet tier to the name of the subnet's network security group. Workload modules add their rules to it."
  value       = { for tier, nsg in azurerm_network_security_group.this : tier => nsg.name }
}

output "application_security_group_ids" {
  description = "Map of application security group short names to IDs. Join VM network interfaces to these."
  value       = { for key, group in azurerm_application_security_group.this : key => group.id }
}

output "security_rule_names" {
  description = "Map of \"<subnet tier>/<security_rules key>\" to the created NSG rule names."
  value       = { for key, rule in azurerm_network_security_rule.this : key => rule.name }
}

################################################################################
# NAT gateway
################################################################################

output "nat_gateway_id" {
  description = "ID of the NAT gateway (null when disabled)."
  value       = var.nat_enabled ? azurerm_nat_gateway.this[0].id : null
}

output "nat_public_ip_addresses" {
  description = "Public IP addresses the module created for the NAT gateway. Empty when the gateway uses nat_public_ip_ids or is disabled."
  value       = azurerm_public_ip.nat[*].ip_address
}

output "nat_public_ip_ids" {
  description = "IDs of the public IP addresses the NAT gateway uses."
  value       = local.nat_public_ip_ids
}

################################################################################
# Private endpoints
################################################################################

output "private_dns_zone_ids" {
  description = "Map of private DNS zone name to ID. Pass the zone of a service to its private endpoint's private_dns_zone_group."
  value       = { for zone, resource in azurerm_private_dns_zone.this : zone => resource.id }
}

################################################################################
# Peering & flow logs
################################################################################

output "vnet_peering_ids" {
  description = "Map of vnet_peerings keys to peering IDs. A peering stays Initiated until the peer network creates the matching peering."
  value       = { for key, peering in azurerm_virtual_network_peering.this : key => peering.id }
}

output "flow_log_id" {
  description = "ID of the virtual network flow log (null when disabled)."
  value       = var.flow_logs_enabled ? azurerm_network_watcher_flow_log.this[0].id : null
}

output "flow_logs_storage_account_id" {
  description = "ID of the storage account flow logs are written to (null when disabled)."
  value       = local.flow_logs_storage_account_id
}
