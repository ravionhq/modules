# rvn-aks-worker

Ravion application chart for a long-running background workload on AKS, ported from
`rvn-eks-worker`. Deployed by the `rvn-aks-worker` module definition
(`compute/aks_service`).

## Differences from rvn-eks-worker

| Concern | rvn-eks-worker | rvn-aks-worker |
| --- | --- | --- |
| Workload identity | EKS Pod Identity association by ServiceAccount name | `serviceAccount.azureClientId` → `azure.workload.identity/client-id` annotation naming the stack's user-assigned managed identity, plus the `azure.workload.identity/use` pod label |
| Secrets | `ravion.secrets[].provider` picks the Secrets Manager or Parameter Store store; `key` is an ARN | One Azure Key Vault store (`ravion.secretStores.keyVault`, default `ravion-azure`); `key` is a secret name, optionally prefixed `secret/`, `key/` or `cert/` |
| Spot burst placement | `eks.amazonaws.com/capacityType` / `karpenter.sh/capacity-type` | `kubernetes.azure.com/scalesetpriority`; the Spot pool tolerates the AKS Spot taint |

All other values match `rvn-eks-worker`; see `values.yaml` and `values.schema.json`.
The schema is the public API: values are added, never removed or repurposed,
within a major version.
