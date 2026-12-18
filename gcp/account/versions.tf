terraform {
  # terraform_data needs 1.4. Ravion's setup command installs a newer
  # Terraform when Cloud Shell has none.
  required_version = ">= 1.5.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0, < 8.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.0, < 4.0"
    }
  }
}

provider "google" {
  project = var.project_id
}
