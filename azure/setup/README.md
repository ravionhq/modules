# Ravion Azure subscription setup

Connects an Azure subscription to Ravion without secrets. Ravion signs its own
OIDC tokens; Microsoft Entra ID accepts them as federated identity credentials
of managed identities this module creates in the `ravion` resource group.

## What it creates

- One user-assigned managed identity per Ravion tier whose purposes grant
  actions or data actions (`ravion-read`, `ravion-ops`, and with the products
  you choose `ravion-compute`, `ravion-sandbox`, `ravion-deploy`), holding
  exactly what Ravion's code calls with it (`catalog.gen.tf.json`, generated
  from Ravion's purpose catalog). A tier's actions are in a custom role at
  subscription scope; its blob data actions are in a separate role assigned
  only on the step-logs container below, so a tier with data actions only
  (`ravion-ops`) has no subscription-scope role. A tier whose purposes grant
  nothing yet gets no identity, role or federated credential.
- One federated identity credential per Ravion service that signs in as a
  tier. Its subject, `rvn:azure:<connection>:<tier>:<service>`, only matches
  tokens Ravion minted for this connection and tier.
- The identities Ravion assigns to the VMs it creates (`ravion-runner`,
  `ravion-sandbox-host`), and Managed Identity Operator on exactly those for
  the tiers that create the VMs.
- A storage account (`rvnlogs...`) with a private `step-logs` container for
  the output of Ravion's runner VMs. The read and ops tiers may read and
  append blobs in that container only: their data actions are in roles
  assigned on the container, not on the subscription. Logs are deleted after
  30 days.
- A report to Ravion with the tenant and the identities' client ids. Ravion
  then signs in as every tier and checks its permissions before it marks the
  subscription connected.

## Run it

Ravion's connect dialog gives you the command, with your connection id and a
one-time onboarding token. In Azure Cloud Shell (Bash):

```sh
terraform init
terraform apply \
  -var subscription_id=<subscription> \
  -var location=<region> \
  -var ravion_account_id=azureact_... \
  -var onboarding_token=...
```

You need Owner (or User Access Administrator plus Contributor) on the
subscription to create the role definitions and assignments.

## Upgrading and removing

Re-run the setup command to install a newer version (see `CHANGELOG.md`). Run
`terraform destroy` to disconnect the subscription; Ravion can no longer sign
in once the identities are gone.
