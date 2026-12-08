################################################################################
# Static public IP address
################################################################################

resource "azurerm_public_ip" "this" {
  count = local.public_ip_creation_enabled ? 1 : 0

  name                = "${var.name}-ip"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = length(var.zones) > 0 ? var.zones : null
  tags                = local.tags
}
