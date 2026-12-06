################################################################################
# Local Values
################################################################################

locals {
  default_tags = {
    ManagedBy = "terraform"
    Module    = "compute/aks"
  }
  tags = merge(local.default_tags, var.tags)

  resource_group_name = var.resource_group_creation_enabled ? azurerm_resource_group.this[0].name : var.resource_group_name

  # The system pool is labelled role=system so the AKS Add-ons module can
  # prefer it.
  system_node_labels = { role = "system" }

  # AKS taints and labels every Spot node with this; declaring the taint keeps
  # plans from showing it as drift and makes the pool's intent explicit.
  spot_taint = "kubernetes.azure.com/scalesetpriority=spot:NoSchedule"

  node_pools = {
    for key, pool in var.node_pools : key => merge(pool, {
      spot = pool.capacity_type == "SPOT"
      taints = concat(
        [for taint in pool.taints : taint.value == null ? "${taint.key}:${taint.effect}" : "${taint.key}=${taint.value}:${taint.effect}"],
        pool.capacity_type == "SPOT" ? [local.spot_taint] : [],
      )
    })
  }

  # BALANCED keeps AKS's autoscaler defaults. OPTIMIZE_UTILIZATION removes
  # nodes after 5 instead of 10 idle minutes, at 70% instead of 50%
  # utilization, and places new nodes in the pool that wastes the least.
  autoscaler_profiles = {
    BALANCED = {
      expander                         = "random"
      scale_down_unneeded              = "10m"
      scale_down_delay_after_add       = "10m"
      scale_down_utilization_threshold = "0.5"
    }
    OPTIMIZE_UTILIZATION = {
      expander                         = "least-waste"
      scale_down_unneeded              = "5m"
      scale_down_delay_after_add       = "5m"
      scale_down_utilization_threshold = "0.7"
    }
  }
  autoscaler_profile = local.autoscaler_profiles[var.autoscaling_profile]

  log_analytics_workspace_id = !var.logging_enabled ? null : (
    var.log_analytics_workspace_id != null ? var.log_analytics_workspace_id : azurerm_log_analytics_workspace.this[0].id
  )
}
