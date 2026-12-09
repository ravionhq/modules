################################################################################
# Karpenter controller (Helm)
#
# CRDs are managed by the dedicated karpenter-crd chart because Helm does not
# upgrade CRDs bundled inside a chart's crds/ directory. Both charts are pinned
# to the same version. The AWS-side prerequisites come from module.karpenter
# in this same stack (see eks_karpenter.tf).
#
# All releases set upgrade_install so an apply adopts a same-named release
# already present in the cluster (e.g. left behind by a deleted module
# instance) instead of failing with "cannot re-use a name that is still in
# use".
################################################################################

resource "helm_release" "karpenter_crd" {
  count = var.karpenter_enabled ? 1 : 0

  name       = "karpenter-crd"
  namespace  = var.karpenter_controller_namespace
  repository = "oci://public.ecr.aws/karpenter"
  chart      = "karpenter-crd"
  version    = var.karpenter_chart_version

  create_namespace = true
  upgrade_install  = true
}

locals {
  # The chart runs two controllers with required per-node anti-affinity and
  # keeps them off Karpenter-provisioned nodes, so each needs its own system
  # node. Karpenter cannot provision a node for itself; on a one-node system
  # group the second replica would stay Pending and every Helm upgrade would
  # time out waiting for it.
  karpenter_controller_replicas = var.system_node_count == null ? 2 : max(1, min(2, var.system_node_count))
}

resource "helm_release" "karpenter" {
  count = var.karpenter_enabled ? 1 : 0

  name       = "karpenter"
  namespace  = var.karpenter_controller_namespace
  repository = "oci://public.ecr.aws/karpenter"
  chart      = "karpenter"
  version    = var.karpenter_chart_version

  skip_crds       = true
  upgrade_install = true

  values = concat(
    [
      yamlencode({
        replicas = local.karpenter_controller_replicas
        settings = {
          clusterName       = var.cluster_name
          interruptionQueue = module.karpenter[0].interruption_queue_name
        }
        # Must match the Pod Identity association created by module.karpenter.
        serviceAccount = {
          name = var.karpenter_controller_service_account
        }
      }),
    ],
    local.karpenter_resilience_values,
    var.karpenter_helm_values,
    # This setting owns the staticCapacity gate. Keep it last so an advanced
    # Helm value cannot leave static capacity enabled after the count is zero,
    # while all other caller settings and feature gates remain intact.
    [
      yamlencode({
        settings = {
          featureGates = {
            staticCapacity = var.karpenter_spot_warm_min_instances > 0
          }
        }
      }),
    ],
  )

  # The controller pod needs the Pod Identity association and interruption
  # queue to exist before it starts. When the AWS Load Balancer Controller is
  # installed in the same apply, wait for its webhook endpoints before the
  # Karpenter chart creates its Service.
  depends_on = [
    helm_release.karpenter_crd,
    helm_release.lb_controller,
    module.karpenter,
  ]
}

################################################################################
# Default NodePool + EC2NodeClass
#
# Delivered as a local chart because the Helm provider is the only Kubernetes
# access this stack has. Nodes launch into the node subnets with the cluster
# security group and the Karpenter node instance profile.
################################################################################

resource "helm_release" "karpenter_default_node_pool" {
  count = var.karpenter_enabled && var.karpenter_default_node_pool_creation_enabled ? 1 : 0

  name      = "karpenter-default-node-pool"
  namespace = var.karpenter_controller_namespace
  chart     = "${path.module}/charts/karpenter-resources"
  # Pinned so a Chart.yaml bump shows in the plan (see lb_controller.tf).
  version = yamldecode(file("${path.module}/charts/karpenter-resources/Chart.yaml")).version

  upgrade_install = true

  values = [
    yamlencode({
      ec2NodeClass = {
        name             = "default"
        instanceProfile  = module.karpenter[0].node_instance_profile_name
        subnetIds        = var.node_subnet_ids
        securityGroupIds = [var.cluster_security_group_id]
        metadataHopLimit = 1
        rootVolume = {
          deviceName = "/dev/xvda"
          size       = var.karpenter_default_node_pool.root_volume_size
          type       = var.karpenter_default_node_pool.root_volume_type
          # Not coalesce(): it rejects "" as a fallback, which broke every install without a customer key.
          kmsKeyId = var.karpenter_default_node_pool.ebs_kms_key_arn != null ? var.karpenter_default_node_pool.ebs_kms_key_arn : ""
        }
        tags = local.tags
      }
      nodePool = {
        name                = "default"
        capacityTypes       = var.karpenter_default_node_pool.capacity_types
        instanceCategories  = var.karpenter_default_node_pool.instance_categories
        architectures       = var.karpenter_default_node_pool.architectures
        cpuLimit            = var.karpenter_default_node_pool.cpu_limit
        expireAfter         = var.karpenter_default_node_pool.expire_after
        consolidationPolicy = var.karpenter_default_node_pool.consolidation_policy
        consolidateAfter    = var.karpenter_default_node_pool.consolidate_after
        # Without a floor Karpenter packs pods onto the cheapest node that fits
        # their requests, and stores outgrow 2-4 GiB nodes.
        minInstanceMemoryMiB = var.karpenter_default_node_pool.min_instance_memory_mib
      }
      spotWarm = {
        minInstances = var.karpenter_spot_warm_min_instances
      }
      # Nodes for the stores alone (see addon_resilience.tf).
      statefulPool = {
        enabled                = local.addon_stateful_pool_enabled
        name                   = local.addon_stateful_pool_name
        taintKey               = local.addon_stateful_taint_key
        expireAfter            = var.addon_stateful_node_pool_expire_after
        terminationGracePeriod = var.addon_stateful_node_pool_termination_grace_period
      }
    }),
  ]

  depends_on = [helm_release.karpenter]
}
