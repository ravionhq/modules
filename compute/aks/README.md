# AKS Cluster

An Azure Kubernetes Service (AKS) cluster with Azure CNI Overlay and Cilium, nodes without public IPs, the OIDC issuer and Workload Identity, Microsoft Entra ID authentication with Azure RBAC and local accounts disabled, a user-assigned control plane identity, an autoscaled system node pool plus optional On-demand or Spot pools, and Container Insights logging.

AKS requires the system pool inline (`default_node_pool`); every other pool is an `azurerm_kubernetes_cluster_node_pool`. Every pool has a `temporary_name_for_rotation`, so a VM size or disk change rotates it through a temporary pool instead of replacing the cluster or deleting the pool first. Node counts are totals across the pool's zones, and the cluster autoscaler owns the running count.

The API server is public by default, but local accounts are disabled, so every request needs a Microsoft Entra token and an Azure RBAC role assignment on this cluster. Terraform runners therefore reach the Kubernetes API without a network path into the VNet. Restrict the endpoint with `api_server_authorized_ip_ranges`, or set `private_cluster_enabled`.

Module definition: `rvn-aks-cluster` ([`rvn-aks-cluster-definition.yml`](rvn-aks-cluster-definition.yml)).

## Usage

```hcl
module "aks" {
  source = "git::https://github.com/ravionhq/modules.git//compute/aks?ref=rvn-aks-cluster@0.1.0"

  name                  = "acme-production"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus2"
  resource_group_name   = "acme-production-aks"
  zones                 = ["1", "2", "3"]

  node_pools = {
    batch = {
      capacity_type = "SPOT"
      vm_size       = "Standard_D8s_v5"
      min_nodes     = 0
      max_nodes     = 20
      taints        = [{ key = "workload", value = "batch", effect = "NoSchedule" }]
    }
  }

  access_members = {
    platform = { principal_id = "11111111-1111-1111-1111-111111111111", role = "Azure Kubernetes Service RBAC Cluster Admin" }
  }

  maintenance_window = { day_of_week = "Sunday", start_time = "02:00" }

  tags = { Team = "platform" }
}
```

The `azurerm` provider authenticates from the environment. On a Ravion runner that is the VM's user-assigned managed identity (`ARM_USE_MSI`, `ARM_CLIENT_ID`, `ARM_TENANT_ID`, `ARM_SUBSCRIPTION_ID`); locally, `az login` works.

## Permissions

The identity running Terraform needs Contributor on the subscription (or the resource groups involved) and permission to create role assignments, such as Role Based Access Control Administrator or User Access Administrator. The module assigns:

| Role | To | On | When |
|------|----|----|------|
| Network Contributor | Control plane identity | `vnet_subnet_id` | A custom subnet is used |
| Network Contributor | Control plane identity | each `internal_load_balancer_subnet_ids` entry | Workloads put private load balancers outside the node subnet |
| Key Vault Crypto User | Control plane identity | `secrets_key_vault_id` | KMS Secrets encryption is on |
| AcrPull | Kubelet identity | Each of `acr_ids` | Registries are listed |
| Azure Kubernetes Service RBAC Cluster Admin | Identity running Terraform | The cluster | `runner_cluster_admin_enabled` (default) |
| The member's AKS RBAC role and Azure Kubernetes Service Cluster User Role | Each access member | The cluster | `access_members` |

Every Kubernetes access grant is scoped to this cluster, so it is owned by this stack and removed with it without affecting other clusters. The runner's cluster admin grant is what lets the [AKS Add-ons](addons) module reach the API. Do not also list the runner's identity in `access_members` with the same role: Azure rejects a duplicate role assignment.

Spot pools get AKS's `kubernetes.azure.com/scalesetpriority=spot:NoSchedule` taint declared explicitly, so pods need a toleration to land there. With `logging_enabled`, the monitoring agent authenticates with its managed identity and sends through a Container Insights data collection rule the module creates.

## Requirements

| Name | Version |
|------|---------|
| opentofu/terraform | >= 1.12.0 |
| azurerm | >= 4.65, < 5.0 |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| name | Name and DNS prefix of the AKS cluster. | `string` | n/a | yes |
| azure_subscription_id | Subscription the cluster is created in. | `string` | n/a | yes |
| location | Azure region, such as `eastus2`. | `string` | n/a | yes |
| resource_group_name | Resource group of the cluster, its identity, and its log workspace. | `string` | n/a | yes |
| resource_group_creation_enabled | Create the resource group. | `bool` | `true` | no |
| zones | Availability zones for nodes. Empty for no zone redundancy. | `list(string)` | `[]` | no |
| tags | Tags merged over `ManagedBy` and `Module`. | `map(string)` | `{}` | no |
| vnet_subnet_id | Existing subnet for nodes. Null lets AKS create a VNet. | `string` | `null` | no |
| internal_load_balancer_subnet_ids | Other subnets for private load balancer frontends; the control plane identity gets Network Contributor on each, once per cluster. | `list(string)` | `[]` | no |
| pod_cidr | Overlay pod CIDR. Null uses `10.244.0.0/16`. | `string` | `null` | no |
| service_cidr | Service CIDR, set with `dns_service_ip`. | `string` | `null` | no |
| dns_service_ip | Cluster DNS Service IP inside `service_cidr`. | `string` | `null` | no |
| cilium_dataplane_enabled | Azure CNI powered by Cilium, which enforces NetworkPolicy. | `bool` | `true` | no |
| outbound_type | `loadBalancer`, `managedNATGateway`, `userAssignedNATGateway`, or `userDefinedRouting`. | `string` | `"loadBalancer"` | no |
| sku_tier | `Free`, `Standard`, or `Premium`. | `string` | `"Standard"` | no |
| automatic_upgrade_channel | `stable`, `rapid`, `patch`, `node-image`, or `none`. | `string` | `"stable"` | no |
| kubernetes_version | Kubernetes version. Only with the `patch`, `node-image`, or `none` channel. | `string` | `null` | no |
| maintenance_window | Weekly upgrade window: `day_of_week`, `start_time`, `duration_hours`, `utc_offset`. | `object` | `null` | no |
| secrets_key_vault_key_id | Versioned Key Vault key for KMS encryption of Secrets. | `string` | `null` | no |
| secrets_key_vault_id | Vault holding that key (Azure RBAC). | `string` | `null` | no |
| key_vault_secrets_provider_enabled | Install the AKS Key Vault Secrets Store CSI driver. | `bool` | `false` | no |
| acr_ids | Container registries the nodes may pull from. | `list(string)` | `[]` | no |
| system_node_pool | System pool: `vm_size`, `min_nodes`, `max_nodes`, `os_disk_size_gb`, `os_disk_type`, `only_critical_addons_enabled`. | `object` | 2-3 `Standard_D2s_v5` | no |
| node_pools | Additional autoscaled pools keyed by a 1-9 character name; names ending in `tmp` are reserved for rotation. | `map(object)` | `{}` | no |
| autoscaling_profile | `BALANCED` or `OPTIMIZE_UTILIZATION`. | `string` | `"BALANCED"` | no |
| private_cluster_enabled | Private API server endpoint only. | `bool` | `false` | no |
| api_server_authorized_ip_ranges | CIDR blocks allowed to reach the public endpoint. | `list(string)` | `[]` | no |
| runner_cluster_admin_enabled | Grant the identity running Terraform cluster admin. | `bool` | `true` | no |
| access_members | Entra principals granted an AKS RBAC role on the cluster: `principal_id` and `role`. | `map(object)` | `{}` | no |
| logging_enabled | Container Insights and control plane logs. | `bool` | `true` | no |
| log_analytics_workspace_id | Existing workspace. Null creates one. | `string` | `null` | no |
| log_retention_days | Retention of the created workspace. | `number` | `30` | no |
| control_plane_log_categories | Control plane log categories sent to the workspace. | `list(string)` | `["kube-audit-admin", "cluster-autoscaler", "guard"]` | no |

## Outputs

| Name | Description |
|------|-------------|
| cluster_name | Name of the AKS cluster. |
| cluster_id | Resource ID of the cluster. |
| resource_group_name | Resource group of the cluster. |
| azure_subscription_id | Subscription the cluster runs in. |
| location | Azure region of the cluster. |
| tenant_id | Entra tenant that authenticates the Kubernetes API. |
| kubernetes_version | Current control plane version. |
| fqdn | Public API server FQDN, or null for a private cluster. |
| private_fqdn | Private API server FQDN, or null for a public cluster. |
| private_cluster_enabled | Whether the API server is private only. |
| oidc_issuer_url | OIDC issuer URL for federated identity credentials. |
| internal_load_balancer_subnet_ids | Subnets besides the node subnet where private load balancer frontends may go. |
| node_resource_group | Resource group AKS manages for nodes. |
| control_plane_identity_id | Resource ID of the control plane identity. |
| control_plane_identity_principal_id | Object ID of the control plane identity. |
| kubelet_identity_object_id | Object ID of the kubelet identity. |
| kubelet_identity_client_id | Client ID of the kubelet identity. |
| key_vault_secrets_provider_client_id | Client ID of the Key Vault secrets provider identity, or null. |
| node_pool_names | Node pool names, keyed by pool key. |
| system_node_labels | Kubernetes labels on the system node pool. |
| system_node_min_nodes | Minimum node count of the system pool. |
| log_analytics_workspace_id | Workspace receiving the cluster's logs, or null. |
