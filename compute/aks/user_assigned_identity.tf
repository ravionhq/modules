################################################################################
# Control plane identity
#
# A user-assigned identity, unlike a system-assigned one, exists before the
# cluster, so its role assignments on a custom subnet or a KMS key vault are in
# place when AKS first uses them, and it survives cluster replacement.
################################################################################

resource "azurerm_user_assigned_identity" "control_plane" {
  name                = "${var.name}-control-plane"
  resource_group_name = local.resource_group_name
  location            = var.location
  tags                = local.tags
}

# With a custom subnet AKS joins nodes and internal load balancers to it.
resource "azurerm_role_assignment" "control_plane_subnet" {
  count = var.vnet_subnet_id == null ? 0 : 1

  scope                = var.vnet_subnet_id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.control_plane.principal_id
  principal_type       = "ServicePrincipal"
}

# KMS etcd encryption wraps the data encryption key with the vault key.
resource "azurerm_role_assignment" "control_plane_kms" {
  count = var.secrets_key_vault_id == null ? 0 : 1

  scope                = var.secrets_key_vault_id
  role_definition_name = "Key Vault Crypto User"
  principal_id         = azurerm_user_assigned_identity.control_plane.principal_id
  principal_type       = "ServicePrincipal"
}
