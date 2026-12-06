################################################################################
# Resource group
################################################################################

# Holds the gallery, the component storage account, the builder identity, and
# the builder and test VMs each deploy starts. Azure refuses to delete it while
# a deploy's image versions or VMs are still in it, so destroying the module
# never deletes an image by accident.
resource "azurerm_resource_group" "this" {
  name     = local.resource_group_name
  location = var.location
  tags     = local.tags
}
