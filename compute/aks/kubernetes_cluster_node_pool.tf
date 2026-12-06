################################################################################
# Additional node pools
#
# User-mode pools for workloads, On-demand or Spot. Node counts are totals
# across the pool's zones, and the cluster autoscaler owns the running count,
# so Terraform only sets the bounds. A VM size or OS disk change rotates the
# pool through a temporary <name>tmp pool instead of deleting it first.
################################################################################

resource "azurerm_kubernetes_cluster_node_pool" "this" {
  for_each = local.node_pools

  name                        = each.key
  temporary_name_for_rotation = "${each.key}tmp"
  kubernetes_cluster_id       = azurerm_kubernetes_cluster.this.id
  mode                        = "User"
  os_type                     = "Linux"

  vm_size              = each.value.vm_size
  auto_scaling_enabled = true
  min_count            = each.value.min_nodes
  max_count            = each.value.max_nodes
  node_count           = each.value.min_nodes
  zones                = var.zones
  vnet_subnet_id       = var.vnet_subnet_id
  os_disk_size_gb      = each.value.os_disk_size_gb
  os_disk_type         = each.value.os_disk_type
  node_labels          = each.value.labels
  node_taints          = each.value.taints
  tags                 = local.tags

  # Spot nodes are deleted on eviction, and a price of -1 pays up to the
  # On-demand price so eviction happens only for capacity.
  priority        = each.value.spot ? "Spot" : "Regular"
  eviction_policy = each.value.spot ? "Delete" : null
  spot_max_price  = each.value.spot ? -1 : null

  # AKS does not surge-upgrade Spot pools, so they take no surge setting.
  dynamic "upgrade_settings" {
    for_each = each.value.spot ? [] : [true]
    content {
      max_surge = "10%"
    }
  }

  lifecycle {
    ignore_changes = [node_count]
  }
}
