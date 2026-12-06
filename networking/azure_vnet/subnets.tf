################################################################################
# Subnets
################################################################################

# One subnet per tier. Azure subnets span every availability zone of the
# region, so there is no per-zone split. Default outbound access is off:
# subnets reach the internet only through the NAT gateway or a public IP.
resource "azurerm_subnet" "this" {
  for_each = local.subnets

  name                            = each.value.name
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = [each.value.cidr]
  default_outbound_access_enabled = false
  service_endpoints               = each.value.service_endpoints

  # Network policies make NSGs and route tables apply to private endpoints.
  private_endpoint_network_policies = each.key == "private-endpoints" ? "Enabled" : "Disabled"

  dynamic "delegation" {
    for_each = each.value.delegation == null ? [] : [each.value.delegation]

    content {
      name = "delegation"

      service_delegation {
        name    = delegation.value
        actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
      }
    }
  }
}
