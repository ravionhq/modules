# Looked up so a missing subnet fails the apply, not a build.
data "azurerm_subnet" "this" {
  name                 = local.subnet_id_parts[3]
  virtual_network_name = local.subnet_id_parts[2]
  resource_group_name  = local.subnet_id_parts[1]

  lifecycle {
    precondition {
      condition     = lower(local.subnet_id_parts[0]) == lower(var.azure_subscription_id)
      error_message = "The subnet_id must be a subnet of the subscription the images are built in, azure_subscription_id."
    }
  }
}
