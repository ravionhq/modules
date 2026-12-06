################################################################################
# Add-on placement
#
# The controllers this module installs are what the cluster needs to recover,
# so a Spot reclaim must never take them all down at once. Each gets:
#
#   1. REQUIRED: a node that is not Spot. AKS labels Spot nodes
#      kubernetes.azure.com/scalesetpriority=spot; every other node lacks the
#      label and matches NotIn.
#   2. PREFERRED: the system node pool (var.system_node_labels). When it is
#      full the scheduler falls back to any other On-demand node instead of
#      leaving the pod Pending.
#   3. A CriticalAddonsOnly toleration, so the add-ons still reach a system
#      pool reserved with that taint.
#
# Values are delivered as their own document ahead of each release's caller
# Helm values, so a caller document can still replace any of it.
################################################################################

locals {
  addon_affinity = {
    nodeAffinity = merge(
      {
        requiredDuringSchedulingIgnoredDuringExecution = {
          nodeSelectorTerms = [{
            matchExpressions = [
              { key = "kubernetes.azure.com/scalesetpriority", operator = "NotIn", values = ["spot"] },
            ]
          }]
        }
      },
      length(var.system_node_labels) == 0 ? {} : {
        preferredDuringSchedulingIgnoredDuringExecution = [{
          weight = 100
          preference = {
            matchExpressions = [
              for key, value in var.system_node_labels : { key = key, operator = "In", values = [value] }
            ]
          }
        }]
      },
    )
  }

  addon_tolerations = [{ key = "CriticalAddonsOnly", operator = "Exists" }]

  addon_pod_placement = {
    affinity    = local.addon_affinity
    tolerations = local.addon_tolerations
  }
}
