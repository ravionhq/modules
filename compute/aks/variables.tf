################################################################################
# General
################################################################################

variable "name" {
  type        = string
  description = "Name of the AKS cluster. Also its DNS prefix and the prefix of the control plane identity and log workspace."

  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]{0,38}[a-z0-9])?$", var.name))
    error_message = "The name must be 1-40 lowercase letters, numbers, and hyphens, start with a letter, and end with a letter or number."
  }
}

variable "azure_subscription_id" {
  type        = string
  description = "ID of the Azure subscription the cluster is created in."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id))
    error_message = "The azure_subscription_id must be a subscription GUID, such as 00000000-0000-0000-0000-000000000000."
  }
}

variable "location" {
  type        = string
  description = "Azure region of the cluster, such as eastus2."

  validation {
    condition     = can(regex("^[a-z][a-z0-9]+$", var.location))
    error_message = "The location must be an Azure region name such as eastus2 (lowercase, no spaces)."
  }
}

variable "resource_group_name" {
  type        = string
  description = "Resource group of the cluster, its control plane identity, and its log workspace. AKS puts the nodes in a separate node resource group it manages."

  validation {
    condition     = can(regex("^[-\\w\\.\\(\\)]{0,89}[-\\w\\(\\)]$", var.resource_group_name))
    error_message = "The resource_group_name must be 1-90 letters, numbers, underscores, hyphens, periods, or parentheses, and must not end with a period."
  }
}

variable "resource_group_creation_enabled" {
  type        = bool
  description = "Create the resource group. When false, resource_group_name must already exist."
  default     = true
}

variable "zones" {
  type        = list(string)
  description = "Availability zones that run nodes, such as [\"1\", \"2\", \"3\"]. Empty places nodes without zone redundancy, which works in every region. Changing it on a pool rotates its nodes."
  default     = []

  validation {
    condition     = alltrue([for zone in var.zones : contains(["1", "2", "3"], zone)])
    error_message = "Zones must be \"1\", \"2\", or \"3\"."
  }
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource the module creates, merged over ManagedBy and Module."
  default     = {}
}

################################################################################
# Network
################################################################################

variable "vnet_subnet_id" {
  type        = string
  description = "Resource ID of an existing subnet for nodes. Null lets AKS create a VNet in the node resource group. The control plane identity is granted Network Contributor on the subnet."
  default     = null

  validation {
    condition     = var.vnet_subnet_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.vnet_subnet_id))
    error_message = "The vnet_subnet_id must be a subnet resource ID: /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<subnet>."
  }
}

variable "pod_cidr" {
  type        = string
  description = "Overlay CIDR pods get IPs from. It is private to the cluster but must not overlap the VNet or networks it routes to. Null uses AKS's 10.244.0.0/16."
  default     = null

  validation {
    condition     = var.pod_cidr == null || can(cidrhost(var.pod_cidr, 0))
    error_message = "The pod_cidr must be a valid IPv4 CIDR block."
  }
}

variable "service_cidr" {
  type        = string
  description = "CIDR for Kubernetes Service IPs. Set together with dns_service_ip. Null uses AKS's 10.0.0.0/16."
  default     = null

  validation {
    condition     = var.service_cidr == null || can(cidrhost(var.service_cidr, 0))
    error_message = "The service_cidr must be a valid IPv4 CIDR block."
  }
}

variable "dns_service_ip" {
  type        = string
  description = "Cluster DNS Service IP, inside service_cidr. Null uses AKS's 10.0.0.10."
  default     = null

  validation {
    condition     = (var.dns_service_ip == null) == (var.service_cidr == null)
    error_message = "Set service_cidr and dns_service_ip together, or neither."
  }
}

variable "cilium_dataplane_enabled" {
  type        = bool
  description = "Use Azure CNI Powered by Cilium (eBPF), which enforces Kubernetes NetworkPolicy. When false, no network policy engine is installed."
  default     = true
}

variable "internal_load_balancer_subnet_ids" {
  type        = list(string)
  description = "Subnets other than the node subnet where workloads may place private load balancer frontends. The control plane identity is granted Network Contributor on each, once for the cluster rather than per workload."
  default     = []

  validation {
    condition     = alltrue([for id in var.internal_load_balancer_subnet_ids : can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", id))])
    error_message = "Each internal_load_balancer_subnet_ids entry must be a subnet resource ID: /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<subnet>."
  }
}

variable "outbound_type" {
  type        = string
  description = "How nodes reach the internet. Nodes never get public IPs; loadBalancer uses the cluster load balancer's outbound rules. userDefinedRouting and userAssignedNATGateway need vnet_subnet_id with that routing in place."
  default     = "loadBalancer"

  validation {
    condition     = contains(["loadBalancer", "managedNATGateway", "userAssignedNATGateway", "userDefinedRouting"], var.outbound_type)
    error_message = "The outbound_type must be loadBalancer, managedNATGateway, userAssignedNATGateway, or userDefinedRouting."
  }

  validation {
    condition     = contains(["loadBalancer", "managedNATGateway"], var.outbound_type) || var.vnet_subnet_id != null
    error_message = "userAssignedNATGateway and userDefinedRouting need vnet_subnet_id."
  }
}

################################################################################
# Cluster
################################################################################

variable "sku_tier" {
  type        = string
  description = "AKS pricing tier. Standard adds the financially backed API server SLA and scales the control plane for larger clusters; Free has no SLA."
  default     = "Standard"

  validation {
    condition     = contains(["Free", "Standard", "Premium"], var.sku_tier)
    error_message = "The sku_tier must be Free, Standard, or Premium."
  }
}

variable "automatic_upgrade_channel" {
  type        = string
  description = "How AKS upgrades the cluster's Kubernetes version: stable (latest patch of minor N-1), rapid (latest supported), patch (latest patch of the current minor), node-image (node images only), or none."
  default     = "stable"

  validation {
    condition     = contains(["stable", "rapid", "patch", "node-image", "none"], var.automatic_upgrade_channel)
    error_message = "The automatic_upgrade_channel must be stable, rapid, patch, node-image, or none."
  }
}

variable "kubernetes_version" {
  type        = string
  description = "Kubernetes version, such as 1.34. Null uses AKS's default. Only with automatic_upgrade_channel patch, node-image, or none, because the stable and rapid channels move the minor version past it."
  default     = null

  validation {
    condition     = var.kubernetes_version == null || can(regex("^[0-9]+\\.[0-9]+(\\.[0-9]+)?$", var.kubernetes_version))
    error_message = "The kubernetes_version must be MAJOR.MINOR or MAJOR.MINOR.PATCH, such as 1.34."
  }

  validation {
    condition     = var.kubernetes_version == null || contains(["patch", "node-image", "none"], var.automatic_upgrade_channel)
    error_message = "Leave kubernetes_version unset with the stable or rapid upgrade channel, or pick the patch, node-image, or none channel."
  }
}

variable "maintenance_window" {
  type = object({
    day_of_week    = string
    start_time     = optional(string, "00:00")
    duration_hours = optional(number, 4)
    utc_offset     = optional(string, "+00:00")
  })
  description = "Weekly window for automatic Kubernetes and node image upgrades. Null lets AKS upgrade at any time."
  default     = null

  validation {
    condition     = var.maintenance_window == null || contains(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"], try(var.maintenance_window.day_of_week, ""))
    error_message = "maintenance_window.day_of_week must be a day name such as Sunday."
  }

  validation {
    condition     = var.maintenance_window == null || can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", try(var.maintenance_window.start_time, "")))
    error_message = "maintenance_window.start_time must be HH:mm in 24-hour time."
  }

  validation {
    condition     = var.maintenance_window == null || (try(var.maintenance_window.duration_hours, 0) >= 4 && try(var.maintenance_window.duration_hours, 0) <= 24)
    error_message = "maintenance_window.duration_hours must be between 4 and 24."
  }

  validation {
    condition     = var.maintenance_window == null || can(regex("^[+-](0[0-9]|1[0-4]):[0-5][0-9]$", try(var.maintenance_window.utc_offset, "")))
    error_message = "maintenance_window.utc_offset must look like +00:00 or -05:00."
  }
}

variable "secrets_key_vault_key_id" {
  type        = string
  description = "Versioned Key Vault key ID (https://<vault>.vault.azure.net/keys/<name>/<version>) for KMS encryption of Kubernetes Secrets in etcd. Set with secrets_key_vault_id. Null keeps Azure's platform encryption at rest."
  default     = null

  validation {
    condition     = var.secrets_key_vault_key_id == null || can(regex("^https://[^/]+/keys/[^/]+/[^/]+$", var.secrets_key_vault_key_id))
    error_message = "The secrets_key_vault_key_id must be a versioned key ID: https://<vault>.vault.azure.net/keys/<name>/<version>."
  }
}

variable "secrets_key_vault_id" {
  type        = string
  description = "Resource ID of the Key Vault holding secrets_key_vault_key_id. The control plane identity is granted Key Vault Crypto User on it; the vault must use Azure RBAC authorization."
  default     = null

  validation {
    condition     = (var.secrets_key_vault_id == null) == (var.secrets_key_vault_key_id == null)
    error_message = "Set secrets_key_vault_key_id and secrets_key_vault_id together, or neither."
  }

  validation {
    condition     = var.secrets_key_vault_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.KeyVault/vaults/[^/]+$", coalesce(var.secrets_key_vault_id, "-")))
    error_message = "The secrets_key_vault_id must be a Key Vault resource ID."
  }
}

variable "key_vault_secrets_provider_enabled" {
  type        = bool
  description = "Install the AKS-managed Secrets Store CSI driver for Azure Key Vault, which mounts Key Vault secrets into pods as files. Secrets are refreshed every two minutes."
  default     = false
}

################################################################################
# Nodes
################################################################################

variable "acr_ids" {
  type        = list(string)
  description = "Azure Container Registry resource IDs the nodes may pull from. The kubelet identity is granted AcrPull on each."
  default     = []

  validation {
    condition     = alltrue([for id in var.acr_ids : can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.ContainerRegistry/registries/[^/]+$", id))])
    error_message = "Every acr_ids entry must be a container registry resource ID."
  }
}

variable "system_node_pool" {
  type = object({
    vm_size                      = optional(string, "Standard_D2s_v5")
    min_nodes                    = optional(number, 2)
    max_nodes                    = optional(number, 3)
    os_disk_size_gb              = optional(number)
    os_disk_type                 = optional(string, "Managed")
    only_critical_addons_enabled = optional(bool, false)
  })
  description = "Always-on, autoscaled system node pool for cluster add-ons. Always On-demand, because AKS requires a regular-priority system pool. Nodes are labelled role=system. only_critical_addons_enabled taints it CriticalAddonsOnly=true:NoSchedule."
  default     = {}

  validation {
    condition     = var.system_node_pool.min_nodes >= 1 && var.system_node_pool.max_nodes >= var.system_node_pool.min_nodes
    error_message = "system_node_pool needs min_nodes >= 1 and max_nodes >= min_nodes."
  }

  validation {
    condition     = contains(["Managed", "Ephemeral"], var.system_node_pool.os_disk_type)
    error_message = "system_node_pool.os_disk_type must be Managed or Ephemeral."
  }
}

variable "node_pools" {
  type = map(object({
    capacity_type   = optional(string, "ON_DEMAND")
    vm_size         = optional(string, "Standard_D4s_v5")
    min_nodes       = optional(number, 0)
    max_nodes       = optional(number, 3)
    os_disk_size_gb = optional(number)
    os_disk_type    = optional(string, "Managed")
    labels          = optional(map(string), {})
    taints = optional(list(object({
      key    = string
      value  = optional(string)
      effect = string
    })), [])
  }))
  description = "Additional autoscaled user node pools, keyed by pool name (1-9 lowercase letters and numbers, starting with a letter and not ending in tmp). Spot pools get AKS's kubernetes.azure.com/scalesetpriority=spot:NoSchedule taint. A VM size or disk change rotates the pool through a temporary <name>tmp pool."
  default     = {}

  validation {
    condition     = alltrue([for key in keys(var.node_pools) : can(regex("^[a-z][a-z0-9]{0,8}$", key)) && key != "system"])
    error_message = "Node pool keys must be 1-9 lowercase letters and numbers, start with a letter, and must not be \"system\"."
  }

  # A rotation goes through <name>tmp, and the system pool through systemtmp, so
  # a key ending in tmp could collide with a rotation pool of another key.
  validation {
    condition     = alltrue([for key in keys(var.node_pools) : !endswith(key, "tmp")])
    error_message = "Node pool keys must not end with \"tmp\"; that suffix is reserved for the temporary pools that VM size and disk changes rotate through."
  }

  validation {
    condition     = alltrue([for pool in values(var.node_pools) : contains(["ON_DEMAND", "SPOT"], pool.capacity_type)])
    error_message = "Node pool capacity_type must be ON_DEMAND or SPOT."
  }

  validation {
    condition     = alltrue([for pool in values(var.node_pools) : pool.min_nodes >= 0 && pool.max_nodes >= 1 && pool.max_nodes >= pool.min_nodes])
    error_message = "Node pools need min_nodes >= 0, max_nodes >= 1, and max_nodes >= min_nodes."
  }

  validation {
    condition     = alltrue([for pool in values(var.node_pools) : contains(["Managed", "Ephemeral"], pool.os_disk_type)])
    error_message = "Node pool os_disk_type must be Managed or Ephemeral."
  }

  validation {
    condition     = alltrue(flatten([for pool in values(var.node_pools) : [for taint in pool.taints : contains(["NoSchedule", "PreferNoSchedule", "NoExecute"], taint.effect)]]))
    error_message = "Taint effects must be NoSchedule, PreferNoSchedule, or NoExecute."
  }
}

variable "autoscaling_profile" {
  type        = string
  description = "Cluster autoscaler profile. OPTIMIZE_UTILIZATION removes underused nodes sooner and packs pods tighter, at the cost of more pod rescheduling."
  default     = "BALANCED"

  validation {
    condition     = contains(["BALANCED", "OPTIMIZE_UTILIZATION"], var.autoscaling_profile)
    error_message = "The autoscaling_profile must be BALANCED or OPTIMIZE_UTILIZATION."
  }
}

################################################################################
# API server endpoint
################################################################################

variable "private_cluster_enabled" {
  type        = bool
  description = "Give the API server only a private endpoint in the VNet. Terraform runners, including the AKS Add-ons module's, must then run inside a network that reaches it. Changing it replaces the cluster."
  default     = false
}

variable "api_server_authorized_ip_ranges" {
  type        = list(string)
  description = "IPv4 CIDR blocks allowed to reach the public API server endpoint. Empty allows any address; every request still needs Microsoft Entra ID authentication. Include the Terraform runners' egress addresses."
  default     = []

  validation {
    condition     = alltrue([for cidr_block in var.api_server_authorized_ip_ranges : can(cidrhost(cidr_block, 0))])
    error_message = "Every api_server_authorized_ip_ranges entry must be a valid IPv4 CIDR block."
  }

  validation {
    condition     = length(var.api_server_authorized_ip_ranges) == 0 || !var.private_cluster_enabled
    error_message = "Authorized IP ranges apply to the public endpoint only; leave them empty for a private cluster."
  }
}

################################################################################
# Access
################################################################################

variable "runner_cluster_admin_enabled" {
  type        = bool
  description = "Grant the identity running Terraform Azure Kubernetes Service RBAC Cluster Admin on this cluster, so later pipelines such as the AKS Add-ons module can manage Kubernetes objects."
  default     = true
}

variable "access_members" {
  type = map(object({
    principal_id = string
    role         = optional(string, "Azure Kubernetes Service RBAC Writer")
  }))
  description = "Microsoft Entra ID users, groups, or service principals (by object ID) granted an AKS RBAC role on this cluster, plus the Cluster User role to fetch its kubeconfig."
  default     = {}

  validation {
    condition = alltrue([for entry in values(var.access_members) : contains([
      "Azure Kubernetes Service RBAC Reader",
      "Azure Kubernetes Service RBAC Writer",
      "Azure Kubernetes Service RBAC Admin",
      "Azure Kubernetes Service RBAC Cluster Admin",
    ], entry.role)])
    error_message = "Access member roles must be Azure Kubernetes Service RBAC Reader, Writer, Admin, or Cluster Admin."
  }

  validation {
    condition     = alltrue([for entry in values(var.access_members) : can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", entry.principal_id))])
    error_message = "Access member principal_id must be a Microsoft Entra ID object ID (a GUID)."
  }
}

################################################################################
# Observability
################################################################################

variable "logging_enabled" {
  type        = bool
  description = "Send container logs and inventory (Container Insights) and the control plane log categories below to a Log Analytics workspace."
  default     = true
}

variable "log_analytics_workspace_id" {
  type        = string
  description = "Existing Log Analytics workspace resource ID for logs. Null creates one for the cluster."
  default     = null

  validation {
    condition     = var.log_analytics_workspace_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.OperationalInsights/workspaces/[^/]+$", coalesce(var.log_analytics_workspace_id, "-")))
    error_message = "The log_analytics_workspace_id must be a Log Analytics workspace resource ID."
  }
}

variable "log_retention_days" {
  type        = number
  description = "Retention of the Log Analytics workspace the module creates."
  default     = 30

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "The log_retention_days must be between 30 and 730."
  }
}

variable "control_plane_log_categories" {
  type        = list(string)
  description = "AKS control plane log categories sent to the workspace. Empty sends none."
  default     = ["kube-audit-admin", "cluster-autoscaler", "guard"]

  validation {
    condition = alltrue([for category in var.control_plane_log_categories : contains([
      "kube-apiserver", "kube-audit", "kube-audit-admin", "kube-controller-manager", "kube-scheduler",
      "cluster-autoscaler", "cloud-controller-manager", "guard", "csi-azuredisk-controller",
      "csi-azurefile-controller", "csi-snapshot-controller",
    ], category)])
    error_message = "Control plane log categories must be kube-apiserver, kube-audit, kube-audit-admin, kube-controller-manager, kube-scheduler, cluster-autoscaler, cloud-controller-manager, guard, csi-azuredisk-controller, csi-azurefile-controller, or csi-snapshot-controller."
  }
}
