terraform {
  required_version = ">= 1.10.0"

  cloud {}

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 4.65, < 5.0"
    }
  }
}
