################################################################################
# Local Values
################################################################################

locals {
  default_tags = {
    ManagedBy = "terraform"
    Module    = "compute/aks/addons"
  }
  tags = merge(local.default_tags, var.tags)

  # Microsoft's fixed application ID for the AKS Microsoft Entra server, the
  # audience of every Kubernetes API token.
  aks_server_app_id = "6dae42f8-4368-4678-94ff-3960e28e3630"

  kube_config = data.azurerm_kubernetes_cluster.this.kube_config[0]

  # Prints a Kubernetes ExecCredential with a Microsoft Entra token for the AKS
  # server application ($1), issued by the instance metadata service to the
  # managed identity $2. Helm runs it each time it connects, so an apply of a
  # saved plan gets a fresh token instead of one fetched at plan time.
  imds_token_script = <<-EOT
    set -eu
    response=$(curl -sSf --retry 3 -H Metadata:true "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=$1&client_id=$2")
    token=$(printf '%s' "$response" | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')
    if [ -z "$token" ]; then
      echo 'The instance metadata service returned no token. kubernetes_token_source = "imds" works only on an Azure VM whose managed identity runs Terraform; use "azurecli" with kubelogin elsewhere.' >&2
      exit 1
    fi
    printf '{"apiVersion":"client.authentication.k8s.io/v1beta1","kind":"ExecCredential","status":{"token":"%s"}}\n' "$token"
  EOT

  tenant_id = data.azurerm_client_config.current.tenant_id

  eso_key_vault_parts               = var.eso_key_vault_id == null ? [] : regex("(?i)/resourceGroups/([^/]+)/providers/Microsoft\\.KeyVault/vaults/([^/]+)$", var.eso_key_vault_id)
  eso_key_vault_resource_group_name = try(local.eso_key_vault_parts[0], null)
  eso_key_vault_name                = try(local.eso_key_vault_parts[1], null)

  eso_secret_scopes = toset([for secret in var.eso_secret_names : "${var.eso_key_vault_id}/secrets/${secret}"])

  eso_allowed_namespaces = sort(distinct(var.eso_allowed_namespaces))
}
