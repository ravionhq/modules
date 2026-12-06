################################################################################
# Builder identity
################################################################################

# The identity of every builder and test VM a deploy starts.
resource "azurerm_user_assigned_identity" "builder" {
  name                = "${var.name}-builder"
  resource_group_name = azurerm_resource_group.this.name
  location            = var.location
  tags                = local.tags
}

# Run Command downloads each component script as the builder identity.
resource "azurerm_role_assignment" "builder_components" {
  scope                = azurerm_storage_container.components.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.builder.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "builder" {
  for_each = { for a in var.builder_role_assignments : "${a.role_definition_name}|${a.scope}" => a }

  scope                = each.value.scope
  role_definition_name = each.value.role_definition_name
  principal_id         = azurerm_user_assigned_identity.builder.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "builder_readers" {
  for_each = toset(var.builder_storage_container_ids)

  scope                = each.value
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.builder.principal_id
  principal_type       = "ServicePrincipal"
}

# Starting a VM with the builder identity attached needs its assign action.
resource "azurerm_role_assignment" "deployers" {
  for_each = toset(var.deployer_principal_ids)

  scope                = azurerm_user_assigned_identity.builder.id
  role_definition_name = "Managed Identity Operator"
  principal_id         = each.value
}
