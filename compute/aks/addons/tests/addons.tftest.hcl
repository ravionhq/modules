mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      client_id = "33333333-3333-3333-3333-333333333333"
    }
  }
  mock_data "azurerm_kubernetes_cluster" {
    defaults = {
      location        = "eastus2"
      oidc_issuer_url = "https://eastus2.oic.prod-aks.azure.com/11111111-1111-1111-1111-111111111111/abcdef/"
      kube_config = [{
        host                   = "https://test-cluster-abcdef.hcp.eastus2.azmk8s.io:443"
        cluster_ca_certificate = "Y2E="
        client_certificate     = ""
        client_key             = ""
        password               = ""
        username               = "clusterUser_test-rg_test-cluster"
      }]
    }
  }
  mock_data "azurerm_key_vault" {
    defaults = {
      vault_uri                  = "https://app-secrets.vault.azure.net/"
      rbac_authorization_enabled = true
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/test-cluster-external-secrets"
      client_id    = "88888888-8888-8888-8888-888888888888"
      principal_id = "99999999-9999-9999-9999-999999999999"
    }
  }
}

mock_provider "http" {
  mock_data "http" {
    defaults = {
      status_code   = 200
      response_body = "{\"access_token\":\"test-token\"}"
    }
  }
}

mock_provider "helm" {}

variables {
  cluster_name          = "test-cluster"
  resource_group_name   = "test-rg"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
}

# The controller's service account must be federated with its identity for
# tokens from this cluster's issuer only.
run "eso_identity_is_federated_with_the_controller_service_account" {
  command = plan

  variables {
    eso_enabled            = true
    eso_key_vault_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/secrets-rg/providers/Microsoft.KeyVault/vaults/app-secrets"
    eso_allowed_namespaces = ["web"]
  }

  assert {
    condition     = azurerm_federated_identity_credential.external_secrets[0].subject == "system:serviceaccount:external-secrets:external-secrets"
    error_message = "The federated credential must name the controller's Kubernetes service account."
  }

  assert {
    condition     = azurerm_federated_identity_credential.external_secrets[0].issuer == "https://eastus2.oic.prod-aks.azure.com/11111111-1111-1111-1111-111111111111/abcdef/" && azurerm_federated_identity_credential.external_secrets[0].audience == tolist(["api://AzureADTokenExchange"])
    error_message = "The federated credential must trust only this cluster's OIDC issuer for the token exchange audience."
  }

  assert {
    condition     = azurerm_role_assignment.external_secrets_vault[0].scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/secrets-rg/providers/Microsoft.KeyVault/vaults/app-secrets" && azurerm_role_assignment.external_secrets_vault[0].principal_id == "99999999-9999-9999-9999-999999999999" && azurerm_role_assignment.external_secrets_vault[0].role_definition_name == "Key Vault Secrets User"
    error_message = "The controller's identity must read secrets in the vault."
  }

  assert {
    condition     = yamldecode(helm_release.external_secrets_store[0].values[0]).vaultUrl == "https://app-secrets.vault.azure.net/" && yamldecode(helm_release.external_secrets_store[0].values[0]).allowedNamespaces == ["web"]
    error_message = "The store must point at the vault and be limited to the allowed namespaces."
  }

  assert {
    condition     = yamldecode(helm_release.external_secrets[0].values[0]).serviceAccount.annotations["azure.workload.identity/client-id"] == "88888888-8888-8888-8888-888888888888"
    error_message = "The controller's service account must name the federated identity."
  }
}

run "eso_secret_names_narrow_access_to_those_secrets" {
  command = plan

  variables {
    eso_enabled            = true
    eso_key_vault_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/secrets-rg/providers/Microsoft.KeyVault/vaults/app-secrets"
    eso_allowed_namespaces = ["web"]
    eso_secret_names       = ["db-password", "api-key"]
  }

  assert {
    condition     = length(azurerm_role_assignment.external_secrets_vault) == 0
    error_message = "Listing secrets must not also grant vault-wide access."
  }

  assert {
    condition = toset(keys(azurerm_role_assignment.external_secrets_secret)) == toset([
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/secrets-rg/providers/Microsoft.KeyVault/vaults/app-secrets/secrets/db-password",
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/secrets-rg/providers/Microsoft.KeyVault/vaults/app-secrets/secrets/api-key",
    ])
    error_message = "Each listed secret must be granted on its own scope."
  }
}

run "addons_stay_off_spot_nodes" {
  command = plan

  variables {
    keda_enabled = true
  }

  assert {
    condition     = strcontains(helm_release.keda[0].values[1], "kubernetes.azure.com/scalesetpriority") && strcontains(helm_release.keda[0].values[1], "CriticalAddonsOnly")
    error_message = "Add-ons must require non-Spot nodes and tolerate CriticalAddonsOnly."
  }
}

run "eso_store_requires_allowed_namespaces" {
  command = plan

  variables {
    eso_enabled      = true
    eso_key_vault_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/secrets-rg/providers/Microsoft.KeyVault/vaults/app-secrets"
  }

  expect_failures = [helm_release.external_secrets_store]
}

run "eso_requires_a_key_vault" {
  command = plan

  variables {
    eso_enabled = true
  }

  expect_failures = [var.eso_key_vault_id]
}

run "eso_vault_must_use_azure_rbac" {
  command = plan

  variables {
    eso_enabled            = true
    eso_key_vault_id       = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/secrets-rg/providers/Microsoft.KeyVault/vaults/app-secrets"
    eso_allowed_namespaces = ["web"]
  }

  override_data {
    target = data.azurerm_key_vault.eso
    values = {
      vault_uri                  = "https://app-secrets.vault.azure.net/"
      rbac_authorization_enabled = false
    }
  }

  expect_failures = [azurerm_role_assignment.external_secrets_vault]
}
