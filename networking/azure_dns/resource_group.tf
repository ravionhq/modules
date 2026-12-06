################################################################################
# Resource group
################################################################################

# A created zone lives in a resource group the module owns, so destroying the
# module removes everything it created. Records in an existing zone go into
# that zone's resource group instead.
resource "azurerm_resource_group" "this" {
  count = var.zone_creation_enabled ? 1 : 0

  name     = coalesce(var.resource_group_name, "${replace(local.domain, ".", "-")}-dns")
  location = var.location
  tags     = local.tags
}
