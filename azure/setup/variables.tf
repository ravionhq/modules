variable "subscription_id" {
  description = "ID of the Azure subscription to connect to Ravion."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$", var.subscription_id))
    error_message = "subscription_id must be a subscription GUID."
  }
}

variable "location" {
  description = "Azure region of the ravion resource group and the managed identities Ravion uses, for example eastus. Ravion can still run resources in any region of the subscription."
  type        = string
}

variable "ravion_account_id" {
  description = "The Ravion connection id (azureact_...) shown in Ravion's connect dialog. The federated identity credentials only accept tokens Ravion minted for this connection."
  type        = string

  validation {
    condition     = can(regex("^azureact_[A-Za-z0-9]+$", var.ravion_account_id))
    error_message = "ravion_account_id must be the azureact_... id from Ravion."
  }
}

variable "onboarding_token" {
  description = "One-time onboarding token from Ravion's connect dialog. Only sent to callback_url to report the setup back; never stored in the subscription."
  type        = string
  sensitive   = true
}

variable "issuer_uri" {
  description = "Ravion's OIDC issuer. Leave the default unless Ravion support gives you another issuer (staging/dev)."
  type        = string
  default     = "https://oidc.ravion.com"

  validation {
    condition     = can(regex("^https://[^/]+(/.*)?$", var.issuer_uri))
    error_message = "issuer_uri must be an https:// URL."
  }
}

variable "callback_url" {
  description = "Ravion endpoint the setup reports to when it finishes."
  type        = string
  default     = "https://api.ravion.com/internal/azure-account/callback"

  validation {
    condition     = can(regex("^https://", var.callback_url)) || can(regex("^http://(localhost|127\\.0\\.0\\.1)(:[0-9]+)?/", var.callback_url))
    error_message = "callback_url must be https:// (http:// is only accepted for localhost)."
  }
}

variable "send_callback" {
  description = "Report the setup to Ravion at the end of apply. Turn off to review the plan without contacting Ravion."
  type        = bool
  default     = true
}

variable "products" {
  description = <<-EOT
    Ravion products to set the subscription up for, on top of the core connection: "sandboxes" (CI
    pipelines, GitHub runners and sandboxes) and "terraform" (Terraform plan and apply steps, which
    run on the sandboxes runner, so it requires "sandboxes"). Ravion's setup command passes the
    products you chose in Ravion; removing one removes what the setup created for it.
  EOT
  type        = set(string)
  default     = ["sandboxes", "terraform"]

  validation {
    condition     = alltrue([for product in var.products : contains(["sandboxes", "terraform"], product)])
    error_message = "products may contain only \"sandboxes\" and \"terraform\"."
  }

  validation {
    condition     = !contains(var.products, "terraform") || contains(var.products, "sandboxes")
    error_message = "The terraform product requires sandboxes: Terraform steps run on the sandboxes runner."
  }
}

variable "runner_roles" {
  description = <<-EOT
    Roles of ravion-runner on the subscription, the identity of the VMs that run your Terraform plans
    and applies, granted only with the terraform product. The default, Contributor, mirrors Ravion's
    AWS and GCP setups: Terraform can create whatever your modules declare. Contributor cannot assign
    roles, so modules that manage role assignments also need "Role Based Access Control
    Administrator" (or User Access Administrator).
  EOT
  type        = list(string)
  default     = ["Contributor"]
}

variable "sandbox_host_roles" {
  description = "Roles of ravion-sandbox-host on the subscription, the identity of sandbox hosts. Storage access is granted per sandbox pool, not here."
  type        = list(string)
  default     = []
}
