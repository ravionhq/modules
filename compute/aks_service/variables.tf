################################################################################
# General
################################################################################

variable "name" {
  type        = string
  description = "Name of the workload. Names the container registry, the load balancer's public IP and the workload identity unless overridden."

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,51}[a-z0-9])?$", var.name))
    error_message = "The name must be 1-53 lowercase letters, numbers, and hyphens, starting and ending with a letter or number."
  }
}

variable "azure_subscription_id" {
  type        = string
  description = "ID of the Azure subscription the cluster runs in."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id))
    error_message = "The azure_subscription_id must be a subscription GUID, such as 00000000-0000-0000-0000-000000000000."
  }
}

variable "location" {
  type        = string
  description = "Azure region of the cluster, such as eastus2. Every resource is created here."

  validation {
    condition     = can(regex("^[a-z][a-z0-9]+$", var.location))
    error_message = "The location must be an Azure region name such as eastus2 (lowercase, no spaces)."
  }
}

variable "resource_group_name" {
  type        = string
  description = "Resource group of the cluster (rvn-aks-cluster's resource_group_name output). The workload's registry, public IP and identity are created in it."

  validation {
    condition     = can(regex("^[-\\w\\.\\(\\)]{0,89}[-\\w\\(\\)]$", var.resource_group_name))
    error_message = "The resource_group_name must be 1-90 letters, numbers, underscores, hyphens, periods, or parentheses, and must not end with a period."
  }
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource the module creates, merged over ManagedBy and Module."
  default     = {}
}

################################################################################
# Cluster and release identity
################################################################################

variable "cluster_name" {
  type        = string
  description = "Name of the AKS cluster the workload runs on, in resource_group_name. Required when workload_release_cleanup_enabled is true or roles are granted."
  default     = null
}

variable "release_name" {
  type        = string
  description = "Name of the Helm release Ravion installs for this workload."
  default     = null

  validation {
    condition     = var.release_name == null || can(regex("^[a-z0-9]([a-z0-9-]{0,51}[a-z0-9])?$", var.release_name))
    error_message = "release_name must be 1-53 lowercase letters, numbers, and hyphens, starting and ending with a letter or number."
  }
}

variable "release_namespace" {
  type        = string
  description = "Kubernetes namespace the Helm release is installed into. The namespace itself is never removed; it may be shared."
  default     = null

  validation {
    condition     = var.release_namespace == null || can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.release_namespace))
    error_message = "release_namespace must be 1-63 lowercase letters, numbers, and hyphens, starting and ending with a letter or number."
  }
}

variable "kubernetes_service_enabled" {
  type        = bool
  description = "Whether the workload's chart renders a Kubernetes Service named after the release. Enables the service_host, service_port and service_url outputs. Only the web workload sets it."
  default     = false
}

variable "container_port" {
  type        = number
  description = "Port the application container listens on, which the chart's ClusterIP Service also listens on."
  default     = 8080

  validation {
    condition     = var.container_port >= 1 && var.container_port <= 65535
    error_message = "The container_port must be between 1 and 65535."
  }
}

################################################################################
# Load balancer (Service of type LoadBalancer)
################################################################################

variable "load_balancer_scheme" {
  type        = string
  description = "external reserves a Standard static public IP for a public frontend on the cluster's Azure load balancer; internal places the frontend on the cluster's internal load balancer. Null for a cluster-only workload."
  default     = null

  validation {
    condition     = var.load_balancer_scheme == null || contains(["external", "internal"], coalesce(var.load_balancer_scheme, "external"))
    error_message = "The load_balancer_scheme must be external, internal, or null."
  }
}

variable "load_balancer_port" {
  type        = number
  description = "Port the load balancer listens on. 443 makes load_balancer_url https; the application then terminates TLS itself."
  default     = 80

  validation {
    condition     = var.load_balancer_port >= 1 && var.load_balancer_port <= 65535
    error_message = "The load_balancer_port must be between 1 and 65535."
  }
}

variable "load_balancer_source_ranges" {
  type        = list(string)
  description = "Client CIDR blocks the cluster's network security group admits to the load balancer. Empty admits every source."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for cidr in var.load_balancer_source_ranges : can(cidrhost(cidr, 0)) && strcontains(cidr, ".")])
    error_message = "Each load_balancer_source_ranges entry must be an IPv4 CIDR block such as 203.0.113.0/24."
  }
}

variable "load_balancer_zones" {
  type        = list(string)
  description = "Availability zones of the public IP, normally the cluster's zones. Empty creates a non-zonal IP, which works in every region."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for zone in var.load_balancer_zones : contains(["1", "2", "3"], zone)])
    error_message = "Zones must be \"1\", \"2\", or \"3\"."
  }
}

variable "load_balancer_domain_name_label" {
  type        = string
  description = "DNS label of the public IP, giving it the name <label>.<location>.cloudapp.azure.com, which load_balancer_url then uses. Null adds no name."
  default     = null

  validation {
    condition     = var.load_balancer_domain_name_label == null || can(regex("^[a-z][a-z0-9-]{1,61}[a-z0-9]$", var.load_balancer_domain_name_label))
    error_message = "load_balancer_domain_name_label must be 3-63 lowercase letters, numbers, and hyphens, starting with a letter and ending with a letter or number."
  }
}

variable "load_balancer_subnet_id" {
  type        = string
  description = "Subnet of the cluster's virtual network the internal frontend is placed in, normally the cluster's node subnet. Null uses the node subnet of a cluster on an AKS-managed virtual network."
  default     = null

  validation {
    condition     = var.load_balancer_subnet_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.load_balancer_subnet_id))
    error_message = "load_balancer_subnet_id must be a subnet resource ID, /subscriptions/<id>/resourceGroups/<rg>/providers/Microsoft.Network/virtualNetworks/<vnet>/subnets/<subnet>."
  }
}

variable "load_balancer_private_ip_address" {
  type        = string
  description = "Static private IP of the internal frontend, inside load_balancer_subnet_id. Null lets Azure assign one on the first deploy, so load_balancer_url stays null."
  default     = null

  validation {
    condition     = var.load_balancer_private_ip_address == null || can(regex("^((25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])$", var.load_balancer_private_ip_address))
    error_message = "load_balancer_private_ip_address must be an IPv4 address."
  }
}

variable "cluster_node_subnet_id" {
  type        = string
  description = "The cluster's node subnet (rvn-aks-cluster's vnet_subnet_id). Null on a cluster with an AKS-managed virtual network."
  default     = null
}

variable "cluster_internal_load_balancer_subnet_ids" {
  type        = list(string)
  description = "rvn-aks-cluster's internal_load_balancer_subnet_ids. A private load balancer must use the node subnet or one of these, where the cluster grants its control plane identity Network Contributor."
  default     = []
}

variable "cluster_control_plane_principal_id" {
  type        = string
  description = "Object ID of the cluster's control plane identity (rvn-aks-cluster's control_plane_identity_principal_id output), granted Network Contributor on the public IP so AKS can attach it. Required when load_balancer_scheme is external."
  default     = null
}

################################################################################
# Container registry
################################################################################

variable "container_registry_creation_enabled" {
  type        = bool
  description = "Create an Azure Container Registry for this workload's images. The module definitions set it for the Dockerfile and Railpack build sources."
  default     = false
}

variable "container_registry_name" {
  type        = string
  description = "Registry name, unique across Azure. Defaults to the workload name without hyphens plus a short hash of its placement."
  default     = null

  validation {
    condition     = var.container_registry_name == null || can(regex("^[a-zA-Z0-9]{5,50}$", var.container_registry_name))
    error_message = "The container_registry_name must be 5-50 letters and numbers."
  }
}

variable "container_registry_sku" {
  type        = string
  description = "Basic, Standard or Premium. Premium adds private endpoints, geo-replication and zone redundancy."
  default     = "Basic"

  validation {
    condition     = contains(["Basic", "Standard", "Premium"], var.container_registry_sku)
    error_message = "The container_registry_sku must be Basic, Standard, or Premium."
  }
}

variable "container_registry_cleanup_enabled" {
  type        = bool
  description = "Run a daily ACR task that deletes all but the most recent container_registry_max_image_count tags of the workload's repository, and untagged manifests."
  default     = true
}

variable "container_registry_max_image_count" {
  type        = number
  description = "Image tags the cleanup task keeps."
  default     = 100

  validation {
    condition     = var.container_registry_max_image_count >= 1
    error_message = "The container_registry_max_image_count must be at least 1."
  }
}

variable "kubelet_identity_object_id" {
  type        = string
  description = "Object ID of the cluster's kubelet identity (rvn-aks-cluster's kubelet_identity_object_id output), granted AcrPull on the registry so nodes pull without a pull secret."
  default     = null
}

variable "container_registry_runner_push_enabled" {
  type        = bool
  description = "Grant AcrPush on the registry to the identity running Terraform, which Ravion builds push as."
  default     = true
}

################################################################################
# Workload Identity
################################################################################

variable "oidc_issuer_url" {
  type        = string
  description = "OIDC issuer URL of the cluster (rvn-aks-cluster's oidc_issuer_url output). Required when roles are granted."
  default     = null
}

variable "workload_identity_service_account_name" {
  type        = string
  description = "Kubernetes service account in release_namespace the federated credential trusts. Defaults to release_name, which is what the rvn-aks-* charts name it."
  default     = null
}

variable "workload_identity_role_assignments" {
  type = list(object({
    role  = string
    scope = string
  }))
  description = "Azure roles granted to a user-assigned managed identity this stack creates for the workload, which the release's Kubernetes service account signs in as through Workload Identity, such as {role = \"Storage Blob Data Reader\", scope = \"<storage account ID>\"}. Empty creates and grants nothing."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for assignment in var.workload_identity_role_assignments : length(trimspace(assignment.role)) > 0 && can(regex("(?i)^/(subscriptions/[^/]+(/.*)?|providers/Microsoft\\.Management/managementGroups/[^/]+)$", assignment.scope))])
    error_message = "Each workload_identity_role_assignments entry needs a role name or role definition ID, and a scope that is an Azure resource ID such as /subscriptions/<id>/resourceGroups/<rg>."
  }

  validation {
    condition     = length(var.workload_identity_role_assignments) == 0 || var.release_namespace != null
    error_message = "workload_identity_role_assignments requires release_namespace: the federated credential's subject names a Kubernetes service account in a namespace."
  }

  validation {
    condition     = length(var.workload_identity_role_assignments) == 0 || (var.cluster_name != null && var.oidc_issuer_url != null)
    error_message = "workload_identity_role_assignments requires cluster_name and oidc_issuer_url: the federated credential trusts only that cluster's issuer."
  }
}

################################################################################
# Workload release teardown
################################################################################

variable "workload_release_cleanup_enabled" {
  type        = bool
  description = "Uninstall the workload's Helm release when this stack is destroyed. Requires cluster_name, release_name and release_namespace."
  default     = false
}

variable "workload_release_helm_version" {
  type        = string
  description = "Helm version downloaded for the uninstall when no `helm` binary is on the PATH of the machine running the destroy."
  default     = "v4.2.4"

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.workload_release_helm_version))
    error_message = "workload_release_helm_version must look like vX.Y.Z."
  }
}

variable "workload_release_uninstall_timeout" {
  type        = string
  description = "How long `helm uninstall --wait` waits for the workload's objects to be gone before the destroy fails."
  default     = "10m"
}
