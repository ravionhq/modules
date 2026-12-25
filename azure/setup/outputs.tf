output "setup_version" {
  description = "Ravion setup version installed in the subscription."
  value       = local.setup_version
}

output "tenant_id" {
  description = "Microsoft Entra tenant of the subscription."
  value       = data.azurerm_subscription.this.tenant_id
}

output "identity_client_ids" {
  description = "Client ids of the managed identities Ravion signs in as (tiers) and assigns to VMs (attached identities)."
  value       = local.identity_client_ids
}

output "logs_storage_account" {
  description = "Storage account whose step-logs container holds the step logs of Azure runner VMs."
  value       = azurerm_storage_account.logs.name
}
