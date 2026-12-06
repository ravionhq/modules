# rvn-aks-cron

Ravion application chart for a scheduled job on AKS, ported from
`rvn-eks-cron`. Deployed by the `rvn-aks-cron` module definition
(`compute/aks_service`).

## Differences from rvn-eks-cron

| Concern | rvn-eks-cron | rvn-aks-cron |
| --- | --- | --- |
| Workload identity | EKS Pod Identity association by ServiceAccount name | `serviceAccount.azureClientId` → `azure.workload.identity/client-id` annotation naming the stack's user-assigned managed identity, plus the `azure.workload.identity/use` pod label |
| Secrets | `ravion.secrets[].provider` picks the Secrets Manager or Parameter Store store; `key` is an ARN | One Azure Key Vault store (`ravion.secretStores.keyVault`, default `ravion-azure`); `key` is a secret name, optionally prefixed `secret/`, `key/` or `cert/` |

All other values match `rvn-eks-cron`; see `values.yaml` and `values.schema.json`.
The schema is the public API: values are added, never removed or repurposed,
within a major version.
