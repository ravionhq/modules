# Changelog

Changes to the Ravion Azure subscription setup. Re-run Ravion's setup command
to install a newer version.

## 1.0.0

- First version: managed identities per Ravion tier with custom roles generated
  from Ravion's purpose catalog, federated identity credentials for Ravion's
  issuer, the identities Ravion assigns to runner VMs and sandbox hosts, and the
  report back to Ravion.
- A storage account (`rvnlogs` and 17 characters derived from the subscription
  id; Entra ID access only, TLS 1.2, no public blobs) with a private
  `step-logs` container for the output of Azure runner VMs. Blobs are deleted
  30 days after their last write. The read and ops tiers' blob data actions are
  granted on that container only.
