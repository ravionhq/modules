variable "policy" {
  type        = string
  description = "Complete tailnet policy file in HuJSON (JSON with comments and trailing commas). Replaces the live policy file."

  validation {
    condition     = length(trimspace(var.policy)) > 0
    error_message = "The policy must not be empty."
  }
}

variable "reset_acl_on_destroy" {
  type        = bool
  description = "Reset the tailnet to Tailscale's default allow-all policy when the module is destroyed. When false, destroying the module leaves the last applied policy in place."
  default     = false
}
