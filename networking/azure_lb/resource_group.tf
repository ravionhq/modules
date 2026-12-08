################################################################################
# Resource group
################################################################################

# The load balancer and its public IP address live in a resource group the
# module owns, so destroying the module removes everything it created. The
# NSG rules go into the backends' NSG, wherever it lives.
resource "azurerm_resource_group" "this" {
  name     = coalesce(var.resource_group_name, "${var.name}-lb")
  location = var.location
  tags     = local.tags
}
