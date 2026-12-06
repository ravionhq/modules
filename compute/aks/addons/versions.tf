################################################################################
# OpenTofu/Terraform and Provider Requirements
################################################################################

terraform {
  required_version = ">= 1.10.0"

  cloud {}

  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
      # 4.65 renamed parent_id to user_assigned_identity_id on federated
      # identity credentials.
      version = ">= 4.65, < 5.0"
    }
    helm = {
      source = "hashicorp/helm"
      # take_ownership on helm_release needs 3.1.0 or newer.
      version = ">= 3.1"
    }
    # Reads the runner's Microsoft Entra token for the Kubernetes API from the
    # VM's instance metadata service.
    http = {
      source  = "hashicorp/http"
      version = ">= 3.4"
    }
  }
}
