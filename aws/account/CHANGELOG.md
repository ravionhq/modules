# Ravion AWS account module: changelog

Generated from Ravion's role versions; the CloudFormation template of the
same version grants exactly the same permissions. The newest version is at
the top and matches `VERSION`.

## 1.0.78

Report setup and disconnection to `/aws-accounts/terraform-callback` with the same API key. If you set `callback_url` explicitly, remove it or use the new URL when upgrading. Destroy uses the new URL even before the first upgraded apply. No AWS permissions change.

## 1.0.77

First release of the Terraform module. To report setup and disconnection,
set `RAVION_API_TOKEN` to a personal or service-account API key in the
environment running `apply` and `destroy`. The key is not stored in state.
