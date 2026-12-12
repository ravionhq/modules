terraform {
  required_version = ">= 1.10.0"

  cloud {}

  required_providers {
    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.30.0"
    }
  }
}
