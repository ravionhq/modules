################################################################################
# Resource group
#
# Holds the cluster, its control plane identity and its log workspace. AKS
# keeps the nodes, load balancer and disks in its own node resource group.
################################################################################

resource "azurerm_resource_group" "this" {
  count = var.resource_group_creation_enabled ? 1 : 0

  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}
