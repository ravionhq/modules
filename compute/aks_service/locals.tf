################################################################################
# Local Values
################################################################################

locals {
  default_tags = {
    ManagedBy = "terraform"
    Module    = "compute/aks_service"
  }
  tags = merge(local.default_tags, var.tags)

  # A short hash of where the workload runs. Identity and registry names are
  # unique per resource group or globally, and include it so stacks for the
  # same workload name on another cluster or subscription do not collide.
  placement_hash = substr(sha256(join("/", [
    var.azure_subscription_id,
    var.resource_group_name,
    coalesce(var.cluster_name, "-"),
    coalesce(var.release_namespace, "-"),
    var.name,
  ])), 0, 6)

  # Addresses other workloads use to reach this service. The in-cluster host is
  # the ClusterIP Service the rvn-aks-web chart names after the release, in the
  # release namespace, so it is knowable before the first deploy creates it.
  # Worker and cron render no Service and leave kubernetes_service_enabled off.
  service_host = var.kubernetes_service_enabled && var.release_name != null && var.release_namespace != null ? "${var.release_name}.${var.release_namespace}.svc.cluster.local" : null
  service_url  = local.service_host != null ? "http://${local.service_host}:${var.container_port}" : null
}
