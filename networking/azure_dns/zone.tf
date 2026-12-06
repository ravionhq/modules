################################################################################
# DNS zone
################################################################################

resource "azurerm_dns_zone" "this" {
  count = local.create_public_zone ? 1 : 0

  name                = local.domain
  resource_group_name = azurerm_resource_group.this[0].name
  tags                = local.tags
}

resource "azurerm_private_dns_zone" "this" {
  count = local.create_private_zone ? 1 : 0

  name                = local.domain
  resource_group_name = azurerm_resource_group.this[0].name
  tags                = local.tags

  lifecycle {
    precondition {
      condition     = length(var.private_zone_virtual_network_ids) > 0
      error_message = "A private zone needs at least one virtual network in private_zone_virtual_network_ids."
    }
  }
}

# A private zone resolves only from the virtual networks linked to it.
resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each = local.create_private_zone ? toset(var.private_zone_virtual_network_ids) : toset([])

  name                  = "${reverse(split("/", each.key))[0]}-${substr(sha1(lower(each.key)), 0, 8)}"
  resource_group_name   = azurerm_resource_group.this[0].name
  private_dns_zone_name = azurerm_private_dns_zone.this[0].name
  virtual_network_id    = each.key
  registration_enabled  = var.private_zone_registration_enabled
  tags                  = local.tags
}
