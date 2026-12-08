################################################################################
# Private DNS zones for private endpoints
################################################################################

# A private endpoint gives a PaaS resource (Storage, Key Vault, Container
# Registry, Azure Cache for Redis, PostgreSQL, ...) a private IP address in the
# private endpoints subnet. Clients resolve the service's public name to that
# address through the matching privatelink zone linked to this network.
resource "azurerm_private_dns_zone" "this" {
  for_each = local.private_dns_zones

  name                = each.key
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each = local.private_dns_zones

  name                  = var.name
  resource_group_name   = azurerm_resource_group.this.name
  private_dns_zone_name = azurerm_private_dns_zone.this[each.key].name
  virtual_network_id    = azurerm_virtual_network.this.id
  registration_enabled  = false
  tags                  = local.tags
}
