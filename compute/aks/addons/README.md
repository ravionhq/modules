# AKS Add-ons

Selectable add-ons for an existing AKS cluster, each toggled independently:

| Add-on | Toggle | Default | What it creates |
|---|---|---|---|
| **KEDA** | `keda_enabled` | `false` | Operator, external metrics API server, admission webhooks and CRDs from the official KEDA Helm chart |
| **cert-manager** | `cert_manager_enabled` | `false` | Controller, webhook, CA injector and CRDs from the official Jetstack Helm chart; CRDs are kept on uninstall |
| **External Secrets Operator** | `eso_enabled` | `false` | The `external-secrets` Helm chart, a user-assigned managed identity per cluster federated with the controller's service account through Workload Identity, Key Vault Secrets User on `eso_key_vault_id` (or on the secrets in `eso_secret_names`), and a `ravion-azure` ClusterSecretStore limited to `eso_allowed_namespaces` (local `charts/external-secrets-resources`) |

AKS itself provides the rest of what the EKS Add-ons module installs: load balancer integration for Services, the Azure Disk and Azure Files CSI drivers, the cluster autoscaler, and Container Insights. Configure those on the [`compute/aks`](..) cluster. AKS also offers a managed KEDA add-on; do not enable it together with `keda_enabled`.

Module definition: `rvn-aks-addons` ([`rvn-aks-addons-definition.yml`](rvn-aks-addons-definition.yml)).

> **Connectivity:** the cluster has local accounts disabled, so the Helm provider authenticates with a Microsoft Entra token for the AKS server application. With `kubernetes_token_source = "imds"` (the default) an exec credential plugin (`sh` and `curl`) asks the instance metadata service for a token for the managed identity running Terraform, as on a Ravion runner; no `kubelogin` or Azure CLI is needed. Because the token is fetched each time Helm connects, applying a saved plan later uses a fresh token. `compute/aks` grants that identity AKS RBAC Cluster Admin (`runner_cluster_admin_enabled`). For local runs set `kubernetes_token_source = "azurecli"`, which runs `kubelogin get-token --login azurecli`. The runner must reach the API server: for a private cluster, or one with authorized IP ranges, run it from a network that can.

## Placement

With `addon_placement_enabled` (the default) every add-on pod requires a node that is not Spot (`kubernetes.azure.com/scalesetpriority` not `spot`), prefers nodes labelled with `system_node_labels` (`role=system`, the label `compute/aks` gives its system pool), and tolerates `CriticalAddonsOnly`. The placement is its own Helm values document ahead of each release's caller values.

## Usage

```hcl
module "aks_addons" {
  source = "git::https://github.com/ravionhq/modules.git//compute/aks/addons?ref=rvn-aks-addons@0.1.0"

  cluster_name          = module.aks.cluster_name
  resource_group_name   = module.aks.resource_group_name
  azure_subscription_id = module.aks.azure_subscription_id

  cert_manager_enabled = true
  keda_enabled         = true

  eso_enabled            = true
  eso_key_vault_id       = azurerm_key_vault.app.id
  eso_allowed_namespaces = ["web", "worker"]
}
```

With the External Secrets Operator on, the identity running Terraform also needs to create a managed identity and federated credential in the cluster's resource group and role assignments on the vault (for example Role Based Access Control Administrator). The vault must use Azure RBAC authorization; a vault on access policies fails the plan, because it would ignore the role assignment.

Each cluster has its own OIDC issuer, so the federated credential accepts only tokens from this cluster's controller service account, and the identity and its grants belong to this cluster's stack alone. To read other vaults, grant `eso_identity_principal_id` access there and create your own SecretStores.

## Requirements

| Name | Version |
|------|---------|
| opentofu/terraform | >= 1.10.0 |
| azurerm | >= 4.65, < 5.0 |
| helm | >= 3.1 |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| cluster_name | Name of the existing AKS cluster. | `string` | n/a | yes |
| resource_group_name | Resource group of the cluster. | `string` | n/a | yes |
| azure_subscription_id | Subscription the cluster runs in. | `string` | n/a | yes |
| kubernetes_token_source | `imds` (managed identity) or `azurecli` (kubelogin). | `string` | `"imds"` | no |
| tags | Tags merged over `ManagedBy` and `Module`. | `map(string)` | `{}` | no |
| addon_placement_enabled | Keep add-ons off Spot nodes, prefer the system pool, tolerate CriticalAddonsOnly. | `bool` | `true` | no |
| system_node_labels | Labels of the system node pool, which add-ons prefer. | `map(string)` | `{ role = "system" }` | no |
| cert_manager_enabled | Install cert-manager. | `bool` | `false` | no |
| cert_manager_namespace | Namespace for cert-manager. | `string` | `"cert-manager"` | no |
| cert_manager_chart_version | Version of the jetstack/cert-manager chart. | `string` | `"v1.21.2"` | no |
| cert_manager_helm_values | Extra Helm values documents for cert-manager. | `list(string)` | `[]` | no |
| keda_enabled | Install KEDA. | `bool` | `false` | no |
| keda_namespace | Namespace for KEDA. | `string` | `"keda"` | no |
| keda_chart_version | Version of the kedacore/keda chart. | `string` | `"2.20.2"` | no |
| keda_helm_values | Extra Helm values documents for KEDA. | `list(string)` | `[]` | no |
| eso_enabled | Install the External Secrets Operator with Key Vault access. | `bool` | `false` | no |
| eso_namespace | Namespace for the operator. | `string` | `"external-secrets"` | no |
| eso_service_account | Kubernetes service account of the controller. | `string` | `"external-secrets"` | no |
| eso_chart_version | Version of the external-secrets chart. | `string` | `"2.11.0"` | no |
| eso_key_vault_id | Key Vault the controller reads. Required when `eso_enabled`. | `string` | `null` | no |
| eso_secret_names | Secrets the controller may read. Empty grants every secret in the vault. | `list(string)` | `[]` | no |
| eso_allowed_namespaces | Namespaces that may use the cluster secret store. Required when the store is created. | `list(string)` | `[]` | no |
| eso_cluster_secret_store_creation_enabled | Create the shared ClusterSecretStore. | `bool` | `true` | no |
| eso_cluster_secret_store_name | Name of the shared store. | `string` | `"ravion-azure"` | no |
| eso_helm_values | Extra Helm values documents for the operator. | `list(string)` | `[]` | no |

## Outputs

| Name | Description |
|------|-------------|
| cluster_name | Name of the AKS cluster the add-ons are installed onto. |
| cert_manager_namespace | Namespace of cert-manager, or null. |
| keda_namespace | Namespace of KEDA, or null. |
| eso_namespace | Namespace of the External Secrets Operator, or null. |
| eso_cluster_secret_store_name | Name of the Key Vault ClusterSecretStore, or null. |
| eso_identity_client_id | Client ID of the identity the External Secrets controller acts as, or null. |
| eso_identity_principal_id | Object ID of that identity, for granting it access to other vaults, or null. |
