################################################################################
# AKS cluster
#
# Azure CNI Overlay networking, nodes without public IPs, Microsoft Entra ID
# authentication with Azure RBAC for Kubernetes authorization and local
# accounts disabled, and the OIDC issuer with Workload Identity so pods get
# Microsoft Entra tokens for their own Kubernetes service accounts.
#
# AKS requires the system node pool inline (default_node_pool). It is rotated
# through a temporary pool when a change needs new nodes, so the cluster is
# never replaced for it.
################################################################################

resource "azurerm_kubernetes_cluster" "this" {
  name                = var.name
  location            = var.location
  resource_group_name = local.resource_group_name
  dns_prefix          = var.name
  sku_tier            = var.sku_tier
  tags                = local.tags

  kubernetes_version        = var.kubernetes_version
  automatic_upgrade_channel = var.automatic_upgrade_channel == "none" ? null : var.automatic_upgrade_channel
  node_os_upgrade_channel   = "NodeImage"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.control_plane.id]
  }

  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  # Every request is authenticated by Microsoft Entra ID and authorized by
  # Azure RBAC role assignments; no static admin credentials exist.
  local_account_disabled            = true
  role_based_access_control_enabled = true

  azure_active_directory_role_based_access_control {
    azure_rbac_enabled = true
    tenant_id          = data.azurerm_client_config.current.tenant_id
  }

  private_cluster_enabled = var.private_cluster_enabled

  dynamic "api_server_access_profile" {
    for_each = length(var.api_server_authorized_ip_ranges) > 0 ? [true] : []
    content {
      authorized_ip_ranges = var.api_server_authorized_ip_ranges
    }
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = var.cilium_dataplane_enabled ? "cilium" : "azure"
    network_policy      = var.cilium_dataplane_enabled ? "cilium" : null
    load_balancer_sku   = "standard"
    outbound_type       = var.outbound_type
    pod_cidr            = var.pod_cidr
    service_cidr        = var.service_cidr
    dns_service_ip      = var.dns_service_ip
  }

  default_node_pool {
    name                         = "system"
    temporary_name_for_rotation  = "systemtmp"
    vm_size                      = var.system_node_pool.vm_size
    auto_scaling_enabled         = true
    min_count                    = var.system_node_pool.min_nodes
    max_count                    = var.system_node_pool.max_nodes
    node_count                   = var.system_node_pool.min_nodes
    zones                        = var.zones
    vnet_subnet_id               = var.vnet_subnet_id
    os_disk_size_gb              = var.system_node_pool.os_disk_size_gb
    os_disk_type                 = var.system_node_pool.os_disk_type
    only_critical_addons_enabled = var.system_node_pool.only_critical_addons_enabled
    node_labels                  = local.system_node_labels
    tags                         = local.tags

    upgrade_settings {
      max_surge = "10%"
    }
  }

  auto_scaler_profile {
    # Keeps zone-spread pools the same size, so zonal scheduling still works.
    balance_similar_node_groups      = true
    expander                         = local.autoscaler_profile.expander
    scale_down_unneeded              = local.autoscaler_profile.scale_down_unneeded
    scale_down_delay_after_add       = local.autoscaler_profile.scale_down_delay_after_add
    scale_down_utilization_threshold = local.autoscaler_profile.scale_down_utilization_threshold
  }

  dynamic "maintenance_window_auto_upgrade" {
    for_each = var.maintenance_window == null ? [] : [var.maintenance_window]
    content {
      frequency   = "Weekly"
      interval    = 1
      day_of_week = maintenance_window_auto_upgrade.value.day_of_week
      start_time  = maintenance_window_auto_upgrade.value.start_time
      duration    = maintenance_window_auto_upgrade.value.duration_hours
      utc_offset  = maintenance_window_auto_upgrade.value.utc_offset
    }
  }

  dynamic "maintenance_window_node_os" {
    for_each = var.maintenance_window == null ? [] : [var.maintenance_window]
    content {
      frequency   = "Weekly"
      interval    = 1
      day_of_week = maintenance_window_node_os.value.day_of_week
      start_time  = maintenance_window_node_os.value.start_time
      duration    = maintenance_window_node_os.value.duration_hours
      utc_offset  = maintenance_window_node_os.value.utc_offset
    }
  }

  dynamic "key_management_service" {
    for_each = var.secrets_key_vault_key_id == null ? [] : [var.secrets_key_vault_key_id]
    content {
      key_vault_key_id         = key_management_service.value
      key_vault_network_access = "Public"
    }
  }

  dynamic "key_vault_secrets_provider" {
    for_each = var.key_vault_secrets_provider_enabled ? [true] : []
    content {
      secret_rotation_enabled  = true
      secret_rotation_interval = "2m"
    }
  }

  dynamic "oms_agent" {
    for_each = var.logging_enabled ? [true] : []
    content {
      log_analytics_workspace_id      = local.log_analytics_workspace_id
      msi_auth_for_monitoring_enabled = true
    }
  }

  lifecycle {
    # The cluster autoscaler owns the running node count.
    ignore_changes = [default_node_pool[0].node_count]
  }

  depends_on = [
    azurerm_role_assignment.control_plane_subnet,
    azurerm_role_assignment.control_plane_kms,
  ]
}
