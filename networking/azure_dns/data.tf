data "azurerm_dns_zone" "existing" {
  count = !var.zone_creation_enabled && !var.private_zone_enabled ? 1 : 0

  name                = local.domain
  resource_group_name = var.zone_resource_group_name

  lifecycle {
    precondition {
      condition     = var.zone_resource_group_name != null
      error_message = "zone_resource_group_name is required when zone_creation_enabled is false."
    }
  }
}

data "azurerm_private_dns_zone" "existing" {
  count = !var.zone_creation_enabled && var.private_zone_enabled ? 1 : 0

  name                = local.domain
  resource_group_name = var.zone_resource_group_name

  lifecycle {
    precondition {
      condition     = var.zone_resource_group_name != null
      error_message = "zone_resource_group_name is required when zone_creation_enabled is false."
    }
  }
}
