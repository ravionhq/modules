# rvn-aks-web

Ravion application chart for a long-running HTTP workload on AKS, ported from
`rvn-eks-web`. Deployed by the `rvn-aks-web` module definition
(`compute/aks_service`).

Renders a Deployment, a ClusterIP Service, a ServiceAccount, and optionally a
HorizontalPodAutoscaler, a PodDisruptionBudget, a NetworkPolicy allow-list, a
KEDA-scaled Spot Deployment, an ExternalSecret, and a LoadBalancer Service.

## Differences from rvn-eks-web

| Concern | rvn-eks-web | rvn-aks-web |
| --- | --- | --- |
| Load balancer | `targetGroupArns` → TargetGroupBinding on a Terraform-owned target group | `loadBalancer.*` → a second Service of type LoadBalancer on the cluster's Azure Standard Load Balancer, pinned to a reserved public IP or a static private IP |
| Load balancer readiness | ELB readiness gate per binding | `externalTrafficPolicy: Local`: Azure sends traffic only to nodes with a ready pod |
| Workload identity | EKS Pod Identity association by ServiceAccount name | `serviceAccount.azureClientId` → `azure.workload.identity/client-id` annotation naming the stack's user-assigned managed identity, plus the `azure.workload.identity/use` pod label |
| Secrets | `ravion.secrets[].provider` picks the Secrets Manager or Parameter Store store; `key` is an ARN | One Azure Key Vault store (`ravion.secretStores.keyVault`, default `ravion-azure`); `key` is a secret name, optionally prefixed `secret/`, `key/` or `cert/` |
| Spot burst placement | `eks.amazonaws.com/capacityType` / `karpenter.sh/capacity-type` | `kubernetes.azure.com/scalesetpriority`; the Spot pool tolerates the AKS Spot taint |

## Load balancer values

| Value | Default | Description |
| --- | --- | --- |
| `loadBalancer.enabled` | `false` | Render the `<fullname>-lb` Service of type LoadBalancer |
| `loadBalancer.internal` | `false` | Use the cluster's internal load balancer instead of a public frontend |
| `loadBalancer.publicIpName` | `""` | Standard static public IP (`azure-pip-name`); public only |
| `loadBalancer.resourceGroup` | `""` | Resource group of that IP (`azure-load-balancer-resource-group`) |
| `loadBalancer.internalSubnet` | `""` | Subnet of the cluster's virtual network for the internal frontend |
| `loadBalancer.privateIpAddress` | `""` | Static private IP in that subnet (`azure-load-balancer-ipv4`); internal only |
| `loadBalancer.port` | `80` | Port the load balancer listens on |
| `loadBalancer.sourceRanges` | `[]` | `loadBalancerSourceRanges`; empty allows every client |
| `loadBalancer.sessionAffinity` | `""` | `ClientIP` keeps a client on one pod |
| `loadBalancer.annotations` | `{}` | Extra `service.beta.kubernetes.io/azure-*` annotations |

The Azure load balancer is layer 4: TLS, host and path routing belong to the
application.

All other values match `rvn-eks-web`; see `values.yaml` and `values.schema.json`.
The schema is the public API: values are added, never removed or repurposed,
within a major version.
