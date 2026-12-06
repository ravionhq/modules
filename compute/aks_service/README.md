# AKS Service

Azure side of a workload on an AKS cluster, the AKS counterpart of
`compute/eks_service` and `compute/gke_service`. The workload's Kubernetes
objects come from the `charts/rvn-aks-*` Helm charts, which Ravion deploys;
this module owns what lives outside the cluster:

- an optional **Azure Container Registry**, for images Ravion builds, with
  admin credentials and anonymous pull off, AcrPull for the cluster's kubelet
  identity, AcrPush for the runner identity builds run as (`az acr login`), and
  a daily ACR task (`acr purge`) that keeps the newest tags;
- an optional **static Standard public IP** that the `rvn-aks-web` chart's
  Service of type LoadBalancer is pinned to (`azure-pip-name`), with Network
  Contributor for the cluster's control plane identity so AKS can attach it, so
  the load balancer URL is known before the first deploy. A private load
  balancer uses the cluster's internal load balancer in a subnet of the
  cluster's virtual network, on a static private IP the module checks belongs
  to the subnet. A subnet other than the node subnet must be one of the
  cluster's `internal_load_balancer_subnet_ids`, which the AKS Cluster module
  grants once for all workloads. When the public IP is removed or replaced,
  the release is uninstalled first so Azure can delete it; the next deploy
  installs it again;
- a **Workload Identity** user-assigned managed identity per stack, holding
  the workload's Azure role assignments, with a federated identity credential
  that trusts the release's Kubernetes service account as issued by the
  cluster's OIDC issuer (the chart sets the `azure.workload.identity/client-id`
  annotation from the client ID output and the `azure.workload.identity/use`
  pod label). Its name includes a hash of the cluster, namespace and service
  account, so stacks on other clusters never share, or revoke, an identity;
- a destroy-time **`helm uninstall`** of the release, authenticated with a
  Microsoft Entra token for the runner's managed identity.

Backs the `rvn-aks-web`, `rvn-aks-worker`, `rvn-aks-cron`, and `rvn-aks-chart`
module definitions.

## Usage

```hcl
module "web" {
  source = "git::https://github.com/ravionhq/modules.git//compute/aks_service?ref=rvn-aks-web@0.1.0"

  name                  = "shop-prod-web"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus2"
  resource_group_name   = "shop-prod-aks"

  release_name      = "shop-prod-web"
  release_namespace = "shop-prod"

  container_registry_creation_enabled = true
  kubelet_identity_object_id          = "11111111-1111-1111-1111-111111111111"

  load_balancer_scheme               = "external"
  load_balancer_zones                = ["1", "2", "3"]
  cluster_control_plane_principal_id = "22222222-2222-2222-2222-222222222222"

  oidc_issuer_url = "https://eastus2.oic.prod-aks.azure.com/<tenant>/<id>/"
  workload_identity_role_assignments = [{
    role  = "Storage Blob Data Reader"
    scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/data/providers/Microsoft.Storage/storageAccounts/shop"
  }]

  workload_release_cleanup_enabled = true
  cluster_name                     = "shop-prod-aks"
}
```

## Requirements

| Name | Version |
|------|---------|
| opentofu/terraform | >= 1.12.0 |
| azurerm | >= 4.65, < 5.0 |

The runner identity needs Contributor on the cluster's resource group (registry,
public IP, managed identity) and permission to create role assignments there and
on each role assignment scope, for example **Role Based Access Control
Administrator**. The release teardown reaches the cluster through the AKS Cluster
module's **Runner cluster admin** role assignment.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| name | Workload name; names the registry, public IP and identity | `string` | n/a | yes |
| azure_subscription_id | Subscription of the cluster | `string` | n/a | yes |
| location | Azure region of the cluster | `string` | n/a | yes |
| resource_group_name | Resource group of the cluster; resources are created here | `string` | n/a | yes |
| tags | Tags merged over ManagedBy and Module | `map(string)` | `{}` | no |
| cluster_name | AKS cluster name (release teardown, identity hash) | `string` | `null` | no |
| release_name | Helm release name | `string` | `null` | no |
| release_namespace | Helm release namespace | `string` | `null` | no |
| kubernetes_service_enabled | Chart renders a Service; enables service_* outputs | `bool` | `false` | no |
| container_port | Container and ClusterIP Service port | `number` | `8080` | no |
| load_balancer_scheme | `external`, `internal`, or `null` | `string` | `null` | no |
| load_balancer_port | Load balancer port; 443 makes the URL https | `number` | `80` | no |
| load_balancer_source_ranges | Client CIDR blocks admitted; empty admits all | `list(string)` | `[]` | no |
| load_balancer_zones | Zones of the public IP | `list(string)` | `[]` | no |
| load_balancer_domain_name_label | DNS label of the public IP | `string` | `null` | no |
| load_balancer_subnet_id | Subnet of an internal frontend | `string` | `null` | no |
| load_balancer_private_ip_address | Static private IP of an internal frontend | `string` | `null` | no |
| cluster_node_subnet_id | The cluster's node subnet | `string` | `null` | no |
| cluster_internal_load_balancer_subnet_ids | The cluster's other private load balancer subnets; the load balancer subnet must be one of these or the node subnet | `list(string)` | `[]` | no |
| cluster_control_plane_principal_id | Control plane identity, granted Network Contributor on the public IP | `string` | `null` | no |
| container_registry_creation_enabled | Create an Azure Container Registry | `bool` | `false` | no |
| container_registry_name | Registry name; defaults to name plus a hash | `string` | `null` | no |
| container_registry_sku | `Basic`, `Standard` or `Premium` | `string` | `"Basic"` | no |
| container_registry_cleanup_enabled | Daily task keeping only the newest tags | `bool` | `true` | no |
| container_registry_max_image_count | Tags kept | `number` | `100` | no |
| kubelet_identity_object_id | Kubelet identity granted AcrPull; required with a registry | `string` | `null` | no |
| container_registry_runner_push_enabled | Grant AcrPush to the runner identity | `bool` | `true` | no |
| oidc_issuer_url | Cluster OIDC issuer | `string` | `null` | no |
| workload_identity_service_account_name | Kubernetes service account federated; defaults to release_name | `string` | `null` | no |
| workload_identity_role_assignments | `{role, scope}` granted to the workload's identity; requires cluster_name, oidc_issuer_url and release_namespace | `list(object)` | `[]` | no |
| workload_release_cleanup_enabled | Uninstall the release on destroy | `bool` | `false` | no |
| workload_release_helm_version | Helm downloaded when none is on PATH | `string` | `"v4.2.4"` | no |
| workload_release_uninstall_timeout | `helm uninstall --wait` timeout | `string` | `"10m"` | no |

## Outputs

| Name | Description |
|------|-------------|
| container_registry_id | Registry resource ID (null if disabled) |
| container_registry_name | Registry name for `az acr login` (null if disabled) |
| container_registry_login_server | `<name>.azurecr.io` (null if disabled) |
| container_registry_repository_url | Image path the chart deploys (null if disabled) |
| load_balancer_public_ip_name | Public IP the chart's Service uses |
| load_balancer_resource_group_name | Resource group of that public IP |
| load_balancer_subnet_name | Subnet of an internal frontend |
| load_balancer_private_ip_address | Static private IP of an internal frontend |
| load_balancer_address | Load balancer IP |
| load_balancer_url | URL through the load balancer |
| load_balancer_source_cidr_blocks | Ranges load balancer traffic reaches pods from |
| service_host | In-cluster Service DNS name |
| service_port | In-cluster Service port |
| service_url | In-cluster URL |
| workload_identity_client_id | Managed identity the release signs in as; the chart's `serviceAccount.azureClientId` |
| workload_identity_principal_id | Object ID of that identity |
| workload_identity_id | Resource ID of that identity |
| azure_subscription_id | Subscription of the resources |
| location | Region of the resources |
| resource_group_name | Resource group of the resources |
