output "policy_id" {
  description = "ID of the managed tailnet policy file."
  value       = tailscale_acl.this.id
}
