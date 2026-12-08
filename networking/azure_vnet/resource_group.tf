################################################################################
# Resource group
################################################################################

# Every resource of the network lives in a resource group the module owns, so
# destroying the module removes everything it created.
resource "azurerm_resource_group" "this" {
  name     = local.resource_group_name
  location = var.location
  tags     = local.tags
}
