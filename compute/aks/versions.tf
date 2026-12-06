################################################################################
# OpenTofu/Terraform and Provider Requirements
################################################################################

terraform {
  required_version = ">= 1.12.0"

  cloud {}

  required_providers {
    # 4.65 renamed parent_id to user_assigned_identity_id on federated identity
    # credentials, which the AKS Add-ons module uses; both modules pin the same
    # range so one provider download serves both.
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 4.65, < 5.0"
    }
  }
}
