# Authenticates from the environment: on a Ravion runner, the VM's
# user-assigned managed identity (ARM_USE_MSI, ARM_CLIENT_ID, ARM_TENANT_ID).
# The subscription is always explicit so a runner connected to another
# subscription cannot change where resources land.
provider "azurerm" {
  subscription_id = var.azure_subscription_id
  features {}
}
