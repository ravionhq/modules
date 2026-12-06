################################################################################
# NAT gateway
################################################################################

resource "azurerm_public_ip" "nat" {
  count = var.nat_enabled && length(var.nat_public_ip_ids) == 0 ? var.nat_public_ip_count : 0

  name                = "${var.name}-nat-${count.index}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = length(var.nat_zones) > 0 ? var.nat_zones : null
  tags                = local.tags
}

resource "azurerm_nat_gateway" "this" {
  count = var.nat_enabled ? 1 : 0

  name                    = "${var.name}-nat"
  location                = azurerm_resource_group.this.location
  resource_group_name     = azurerm_resource_group.this.name
  sku_name                = "Standard"
  idle_timeout_in_minutes = var.nat_idle_timeout_minutes
  zones                   = length(var.nat_zones) > 0 ? var.nat_zones : null
  tags                    = local.tags

  lifecycle {
    precondition {
      condition     = length(var.nat_public_ip_ids) > 0 || var.nat_public_ip_count > 0
      error_message = "A NAT gateway needs at least one public IP address: set nat_public_ip_count above 0 or list nat_public_ip_ids."
    }
  }
}

resource "azurerm_nat_gateway_public_ip_association" "this" {
  for_each = { for index, id in local.nat_public_ip_ids : tostring(index) => id }

  nat_gateway_id       = azurerm_nat_gateway.this[0].id
  public_ip_address_id = each.value
}

# Only the workload tiers egress through NAT. Database and private endpoint
# subnets hold managed services that do not need it.
resource "azurerm_subnet_nat_gateway_association" "this" {
  for_each = var.nat_enabled ? toset([for tier in ["public", "private"] : tier if contains(keys(local.subnets), tier)]) : toset([])

  subnet_id      = azurerm_subnet.this[each.key].id
  nat_gateway_id = azurerm_nat_gateway.this[0].id
}
