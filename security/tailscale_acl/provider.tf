# Credentials are supplied by the runner, never by Terraform variables:
# TAILSCALE_OAUTH_CLIENT_ID and TAILSCALE_OAUTH_CLIENT_SECRET, an OAuth client
# with the policy_file scope. The tailnet is the OAuth client's own.
provider "tailscale" {}
