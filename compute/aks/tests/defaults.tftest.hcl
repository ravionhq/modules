mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      object_id = "22222222-2222-2222-2222-222222222222"
      client_id = "33333333-3333-3333-3333-333333333333"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/test-cluster-control-plane"
      principal_id = "44444444-4444-4444-4444-444444444444"
    }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.OperationalInsights/workspaces/test-cluster-logs"
    }
  }
  mock_resource "azurerm_monitor_data_collection_rule" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.Insights/dataCollectionRules/MSCI-eastus2-test-cluster"
    }
  }
  mock_resource "azurerm_kubernetes_cluster" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.ContainerService/managedClusters/test-cluster"
    }
  }
}

variables {
  name                  = "test-cluster"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus2"
  resource_group_name   = "test-rg"
}

run "entra_rbac_workload_identity_and_overlay_networking_by_default" {
  command = plan

  assert {
    condition     = azurerm_kubernetes_cluster.this.oidc_issuer_enabled && azurerm_kubernetes_cluster.this.workload_identity_enabled
    error_message = "The OIDC issuer and Workload Identity must be enabled."
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.local_account_disabled && azurerm_kubernetes_cluster.this.azure_active_directory_role_based_access_control[0].azure_rbac_enabled
    error_message = "Static local accounts must be disabled and Azure RBAC must authorize the Kubernetes API."
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.network_profile[0].network_plugin_mode == "overlay" && azurerm_kubernetes_cluster.this.network_profile[0].network_policy == "cilium"
    error_message = "Azure CNI Overlay with Cilium network policy must be the default."
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.identity[0].type == "UserAssigned" && one(azurerm_kubernetes_cluster.this.identity[0].identity_ids) == azurerm_user_assigned_identity.control_plane.id
    error_message = "The control plane must run as the module's user-assigned identity."
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.default_node_pool[0].node_labels == tomap({ role = "system" }) && azurerm_kubernetes_cluster.this.default_node_pool[0].auto_scaling_enabled
    error_message = "The system pool must be autoscaled and labelled role=system."
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.tags["ManagedBy"] == "terraform" && azurerm_kubernetes_cluster.this.tags["Module"] == "compute/aks"
    error_message = "Default tags must be applied."
  }

  assert {
    condition     = azurerm_role_assignment.runner_cluster_admin[0].principal_id == "22222222-2222-2222-2222-222222222222" && azurerm_role_assignment.runner_cluster_admin[0].role_definition_name == "Azure Kubernetes Service RBAC Cluster Admin"
    error_message = "The identity running Terraform must be cluster admin so the add-ons pipeline can reach the API."
  }

  assert {
    condition     = length(azurerm_log_analytics_workspace.this) == 1 && length(azurerm_monitor_data_collection_rule_association.container_insights) == 1
    error_message = "Logging must create a workspace and associate Container Insights by default."
  }
}

run "spot_pool_is_tainted_and_evicted_by_delete" {
  command = plan

  variables {
    node_pools = {
      batch = {
        capacity_type = "SPOT"
        max_nodes     = 10
        taints        = [{ key = "workload", value = "batch", effect = "NoSchedule" }]
      }
      web = {}
    }
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.this["batch"].priority == "Spot" && azurerm_kubernetes_cluster_node_pool.this["batch"].eviction_policy == "Delete" && azurerm_kubernetes_cluster_node_pool.this["batch"].spot_max_price == -1
    error_message = "Spot pools must be Spot priority, deleted on eviction, and capped at the On-demand price."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.this["batch"].node_taints == tolist(["workload=batch:NoSchedule", "kubernetes.azure.com/scalesetpriority=spot:NoSchedule"])
    error_message = "Spot pools must keep their own taints plus AKS's Spot taint."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.this["web"].priority == "Regular" && length(azurerm_kubernetes_cluster_node_pool.this["web"].upgrade_settings) == 1 && azurerm_kubernetes_cluster_node_pool.this["web"].temporary_name_for_rotation == "webtmp"
    error_message = "On-demand pools must be Regular priority with surge upgrades and a rotation name."
  }

  assert {
    condition     = azurerm_kubernetes_cluster_node_pool.this["batch"].node_count == 0
    error_message = "A pool with no minimum must start empty."
  }
}

run "custom_subnet_and_kms_grant_the_control_plane_identity" {
  command = plan

  variables {
    vnet_subnet_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/net/providers/Microsoft.Network/virtualNetworks/vnet/subnets/aks"
    secrets_key_vault_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/kv/providers/Microsoft.KeyVault/vaults/kms"
    secrets_key_vault_key_id = "https://kms.vault.azure.net/keys/etcd/0123456789abcdef"
  }

  assert {
    condition     = azurerm_role_assignment.control_plane_subnet[0].principal_id == "44444444-4444-4444-4444-444444444444" && azurerm_role_assignment.control_plane_subnet[0].role_definition_name == "Network Contributor"
    error_message = "The control plane identity must manage the custom subnet."
  }

  assert {
    condition     = azurerm_role_assignment.control_plane_kms[0].role_definition_name == "Key Vault Crypto User" && azurerm_kubernetes_cluster.this.key_management_service[0].key_vault_key_id == "https://kms.vault.azure.net/keys/etcd/0123456789abcdef"
    error_message = "KMS encryption must use the key and grant the control plane identity on its vault."
  }
}

run "access_members_get_a_cluster_scoped_role_and_cluster_user" {
  command = plan

  variables {
    access_members = {
      platform = { principal_id = "77777777-7777-7777-7777-777777777777", role = "Azure Kubernetes Service RBAC Admin" }
    }
  }

  assert {
    condition     = azurerm_role_assignment.access["platform"].role_definition_name == "Azure Kubernetes Service RBAC Admin" && azurerm_role_assignment.access_cluster_user["platform"].role_definition_name == "Azure Kubernetes Service Cluster User Role"
    error_message = "Members must get their AKS RBAC role and the Cluster User role."
  }

  assert {
    condition     = azurerm_role_assignment.access["platform"].scope == azurerm_kubernetes_cluster.this.id
    error_message = "Member grants must be scoped to this cluster only."
  }
}

run "existing_workspace_and_maintenance_window" {
  command = plan

  variables {
    log_analytics_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/logs/providers/Microsoft.OperationalInsights/workspaces/shared"
    maintenance_window         = { day_of_week = "Sunday", start_time = "02:00" }
  }

  assert {
    condition     = length(azurerm_log_analytics_workspace.this) == 0 && azurerm_kubernetes_cluster.this.oms_agent[0].log_analytics_workspace_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/logs/providers/Microsoft.OperationalInsights/workspaces/shared"
    error_message = "An existing workspace must be used instead of creating one."
  }

  assert {
    condition     = azurerm_kubernetes_cluster.this.maintenance_window_auto_upgrade[0].day_of_week == "Sunday" && azurerm_kubernetes_cluster.this.maintenance_window_node_os[0].duration == 4
    error_message = "Both upgrade windows must follow the maintenance window."
  }
}

run "authorized_ranges_conflict_with_a_private_cluster" {
  command = plan

  variables {
    private_cluster_enabled         = true
    api_server_authorized_ip_ranges = ["203.0.113.0/24"]
  }

  expect_failures = [var.api_server_authorized_ip_ranges]
}

run "pinned_version_needs_a_non_minor_upgrading_channel" {
  command = plan

  variables {
    kubernetes_version = "1.34"
  }

  expect_failures = [var.kubernetes_version]
}

run "kms_key_requires_its_vault" {
  command = plan

  variables {
    secrets_key_vault_key_id = "https://kms.vault.azure.net/keys/etcd/0123456789abcdef"
  }

  expect_failures = [var.secrets_key_vault_id]
}

run "pool_names_ending_in_tmp_are_reserved_for_rotation" {
  command = plan

  variables {
    node_pools = {
      web    = {}
      webtmp = {}
    }
  }

  expect_failures = [var.node_pools]
}

run "internal_load_balancer_subnets_are_granted_once_per_cluster" {
  command = plan

  variables {
    vnet_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/aks-nodes"
    internal_load_balancer_subnet_ids = [
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/ilb",
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourcegroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/AKS-NODES",
    ]
  }

  assert {
    condition     = keys(azurerm_role_assignment.control_plane_load_balancer_subnet) == ["/subscriptions/00000000-0000-0000-0000-000000000000/resourcegroups/network/providers/microsoft.network/virtualnetworks/main/subnets/ilb"]
    error_message = "Each extra subnet gets one grant; the node subnet, in any case, already has one."
  }

  assert {
    condition     = one(values(azurerm_role_assignment.control_plane_load_balancer_subnet)).role_definition_name == "Network Contributor"
    error_message = "AKS needs Network Contributor on the subnet to create a frontend there."
  }
}
