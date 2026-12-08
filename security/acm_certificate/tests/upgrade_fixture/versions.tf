# Replaces the module's versions.tf, which has a cloud {} backend.
terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}
