################################################################################
# OpenTofu/Terraform and Provider Requirements
################################################################################

terraform {
  required_version = ">= 1.12.0"

  cloud {}

  required_providers {
    # Same range as compute/aks and compute/aks/addons, so one provider
    # download serves every AKS stack.
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 4.65, < 5.0"
    }
  }
}
