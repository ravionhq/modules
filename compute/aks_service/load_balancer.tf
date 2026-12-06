################################################################################
# Load balancer address
#
# The web chart renders a Service of type LoadBalancer for the workload, which
# the AKS cloud provider programs as a frontend and rules on the cluster's
# Standard Azure Load Balancer, pinned to an address reserved here so it, and
# the URL built from it, are known when the stack applies, before any deploy,
# and survive the Service being recreated. A null load_balancer_scheme is a
# cluster-only service: no address and no LoadBalancer Service.
#
#   external: a Standard static public IP in the cluster's resource group
#             (azure-pip-name and azure-load-balancer-resource-group). The
#             cluster's control plane identity gets Network Contributor on it,
#             which AKS needs to attach an IP outside the node resource group.
#   internal: a frontend on the cluster's internal load balancer in a subnet of
#             the cluster's virtual network (azure-load-balancer-internal-subnet),
#             on load_balancer_private_ip_address when set
#             (azure-load-balancer-ipv4). Azure has no reservation for a private
#             IP, so the stack checks it belongs to the subnet instead. A
#             subnet other than the node subnet (cluster_node_subnet_id) gets
#             its own Network Contributor grant for the control plane identity.
################################################################################

locals {
  load_balancer_enabled = var.load_balancer_scheme != null

  # Includes the placement hash: workloads of the same name in another
  # namespace or cluster can share the resource group.
  load_balancer_public_ip_name = "pip-${var.name}-${local.placement_hash}"

  load_balancer_subnet_parts = var.load_balancer_subnet_id == null ? [] : regex("(?i)/resourceGroups/([^/]+)/providers/Microsoft\\.Network/virtualNetworks/([^/]+)/subnets/([^/]+)$", var.load_balancer_subnet_id)
  load_balancer_subnet_name  = var.load_balancer_scheme == "internal" ? try(local.load_balancer_subnet_parts[2], null) : null

  load_balancer_private_ip_address = var.load_balancer_scheme == "internal" ? var.load_balancer_private_ip_address : null

  # rvn-aks-cluster grants the control plane identity Network Contributor on
  # the node subnet only, so a frontend in any other subnet needs its own grant.
  load_balancer_subnet_grant_enabled = (
    var.load_balancer_scheme == "internal" && var.load_balancer_subnet_id != null &&
    lower(coalesce(var.cluster_node_subnet_id, "-")) != lower(coalesce(var.load_balancer_subnet_id, "-"))
  )

  load_balancer_address = (
    var.load_balancer_scheme == "external" ? one(azurerm_public_ip.load_balancer[*].ip_address) :
    local.load_balancer_private_ip_address
  )

  # A public IP's DNS name, when it has one, is a stable name for the URL.
  load_balancer_host = (
    var.load_balancer_scheme == "external" && var.load_balancer_domain_name_label != null ? one(azurerm_public_ip.load_balancer[*].fqdn) :
    local.load_balancer_address
  )
  load_balancer_scheme_prefix = var.load_balancer_port == 443 ? "https" : "http"
  load_balancer_port_suffix   = contains([80, 443], var.load_balancer_port) ? "" : ":${var.load_balancer_port}"
  load_balancer_url           = local.load_balancer_enabled && local.load_balancer_host != null ? "${local.load_balancer_scheme_prefix}://${local.load_balancer_host}${local.load_balancer_port_suffix}" : null

  # The Service uses externalTrafficPolicy Local, so requests reach pods with
  # the client's own address: the chart's ingress allow-list admits the
  # clients the network security group admits (every source by default), and
  # the Azure platform address the load balancer's health probes come from.
  # https://learn.microsoft.com/azure/virtual-network/what-is-ip-address-168-63-129-16
  azure_health_probe_cidr_blocks = ["168.63.129.16/32"]
  load_balancer_source_cidr_blocks = local.load_balancer_enabled ? sort(distinct(concat(
    length(var.load_balancer_source_ranges) > 0 ? var.load_balancer_source_ranges : ["0.0.0.0/0"],
    local.azure_health_probe_cidr_blocks,
  ))) : []
}

resource "azurerm_public_ip" "load_balancer" {
  count = var.load_balancer_scheme == "external" ? 1 : 0

  name                = local.load_balancer_public_ip_name
  resource_group_name = var.resource_group_name
  location            = var.location
  sku                 = "Standard"
  allocation_method   = "Static"
  zones               = var.load_balancer_zones
  domain_name_label   = var.load_balancer_domain_name_label
  tags                = local.tags
}

resource "azurerm_role_assignment" "load_balancer_public_ip" {
  count = var.load_balancer_scheme == "external" ? 1 : 0

  scope                = azurerm_public_ip.load_balancer[0].id
  role_definition_name = "Network Contributor"
  principal_id         = var.cluster_control_plane_principal_id
  principal_type       = "ServicePrincipal"

  lifecycle {
    precondition {
      condition     = var.cluster_control_plane_principal_id != null
      error_message = "A public load balancer needs cluster_control_plane_principal_id (rvn-aks-cluster's control_plane_identity_principal_id output): AKS attaches the public IP as the cluster's control plane identity."
    }
  }
}

resource "azurerm_role_assignment" "load_balancer_subnet" {
  count = local.load_balancer_subnet_grant_enabled ? 1 : 0

  scope                = var.load_balancer_subnet_id
  role_definition_name = "Network Contributor"
  principal_id         = var.cluster_control_plane_principal_id
  principal_type       = "ServicePrincipal"

  lifecycle {
    precondition {
      condition     = var.cluster_control_plane_principal_id != null
      error_message = "A private load balancer outside the cluster's node subnet needs cluster_control_plane_principal_id (rvn-aks-cluster's control_plane_identity_principal_id output): AKS creates the frontend in that subnet as the cluster's control plane identity."
    }
  }
}

# Records the internal frontend's placement and checks it before any deploy
# tries to use it. Owns nothing in Azure.
resource "terraform_data" "load_balancer_internal" {
  count = var.load_balancer_scheme == "internal" ? 1 : 0

  input = {
    subnet_name        = local.load_balancer_subnet_name
    private_ip_address = local.load_balancer_private_ip_address
  }

  lifecycle {
    precondition {
      condition = var.load_balancer_private_ip_address == null || var.load_balancer_subnet_id == null || anytrue([
        for prefix in try(data.azurerm_subnet.load_balancer[0].address_prefixes, []) :
        strcontains(prefix, ".") && cidrcontains(prefix, coalesce(var.load_balancer_private_ip_address, "0.0.0.0"))
      ])
      error_message = "load_balancer_private_ip_address ${coalesce(var.load_balancer_private_ip_address, "-")} is not in the address range of the subnet ${coalesce(var.load_balancer_subnet_id, "-")}."
    }
  }
}
