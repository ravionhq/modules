mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "11111111-1111-1111-1111-111111111111"
      object_id = "22222222-2222-2222-2222-222222222222"
      client_id = "33333333-3333-3333-3333-333333333333"
    }
  }
  mock_data "azurerm_subnet" {
    defaults = {
      address_prefixes = ["10.240.0.0/16"]
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/aks-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-web-4f97c2"
      client_id    = "55555555-5555-5555-5555-555555555555"
      principal_id = "66666666-6666-6666-6666-666666666666"
    }
  }
  mock_resource "azurerm_container_registry" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/aks-rg/providers/Microsoft.ContainerRegistry/registries/web4f97c2"
      login_server = "web4f97c2.azurecr.io"
    }
  }
  mock_resource "azurerm_public_ip" {
    defaults = {
      id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/aks-rg/providers/Microsoft.Network/publicIPAddresses/pip-web"
      ip_address = "203.0.113.10"
      fqdn       = "shop-web.eastus2.cloudapp.azure.com"
    }
  }
}

variables {
  name                  = "web"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus2"
  resource_group_name   = "aks-rg"
  release_name          = "web"
  release_namespace     = "shop-prod"
}

run "workload_identity_federates_a_managed_identity_of_this_stack" {
  command = plan

  variables {
    cluster_name    = "aks-a"
    oidc_issuer_url = "https://eastus2.oic.prod-aks.azure.com/11111111-1111-1111-1111-111111111111/aaaa/"
    workload_identity_role_assignments = [
      { role = "Storage Blob Data Reader", scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/data/providers/Microsoft.Storage/storageAccounts/shop" },
      { role = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/4633458b-17de-408a-b874-0445c86b69e6", scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/data/providers/Microsoft.KeyVault/vaults/shop" },
    ]
  }

  # sha256("<subscription>/aks-rg/aks-a/shop-prod/web") starts with 4f97c2.
  assert {
    condition     = azurerm_user_assigned_identity.workload[0].name == "id-web-4f97c2"
    error_message = "The identity name must be the workload name plus a hash of the subscription, resource group, cluster, namespace and service account."
  }

  assert {
    condition = (
      azurerm_federated_identity_credential.workload[0].issuer == "https://eastus2.oic.prod-aks.azure.com/11111111-1111-1111-1111-111111111111/aaaa/" &&
      azurerm_federated_identity_credential.workload[0].subject == "system:serviceaccount:shop-prod:web" &&
      azurerm_federated_identity_credential.workload[0].audience == tolist(["api://AzureADTokenExchange"])
    )
    error_message = "Only the release's Kubernetes service account, named after the release, as issued by this cluster's OIDC issuer, may sign in as the identity."
  }

  assert {
    condition     = length(azurerm_role_assignment.workload) == 2
    error_message = "Each listed role assignment must be created once."
  }

  assert {
    condition = (
      azurerm_role_assignment.workload["Storage Blob Data Reader|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/data/providers/Microsoft.Storage/storageAccounts/shop"].role_definition_name == "Storage Blob Data Reader" &&
      azurerm_role_assignment.workload["/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/4633458b-17de-408a-b874-0445c86b69e6|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/data/providers/Microsoft.KeyVault/vaults/shop"].role_definition_id == "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/4633458b-17de-408a-b874-0445c86b69e6"
    )
    error_message = "A role name maps to role_definition_name and a role definition ID to role_definition_id."
  }

  assert {
    condition     = output.workload_identity_client_id == "55555555-5555-5555-5555-555555555555"
    error_message = "The client ID output is what the chart annotates the Kubernetes service account with."
  }
}

# Each stack must own a distinct identity, so destroying one never revokes the
# access of another stack running the same namespace and release elsewhere.
run "another_cluster_with_the_same_release_gets_its_own_identity" {
  command = plan

  variables {
    cluster_name                       = "aks-b"
    oidc_issuer_url                    = "https://eastus2.oic.prod-aks.azure.com/11111111-1111-1111-1111-111111111111/bbbb/"
    workload_identity_role_assignments = [{ role = "Reader", scope = "/subscriptions/00000000-0000-0000-0000-000000000000" }]
  }

  # sha256("<subscription>/aks-rg/aks-b/shop-prod/web") starts with 0039a6.
  assert {
    condition     = azurerm_user_assigned_identity.workload[0].name == "id-web-0039a6"
    error_message = "A second cluster running the same namespace and release must get a different identity than aks-a (id-web-4f97c2)."
  }
}

run "custom_service_account_name_is_federated" {
  command = plan

  variables {
    cluster_name                           = "aks-a"
    oidc_issuer_url                        = "https://eastus2.oic.prod-aks.azure.com/t/a/"
    workload_identity_service_account_name = "nats"
    workload_identity_role_assignments     = [{ role = "Reader", scope = "/subscriptions/00000000-0000-0000-0000-000000000000" }]
  }

  assert {
    condition     = azurerm_federated_identity_credential.workload[0].subject == "system:serviceaccount:shop-prod:nats"
    error_message = "A chart whose ServiceAccount is not named after the release must be federated under its own name."
  }
}

run "no_roles_means_no_identity" {
  command = plan

  assert {
    condition     = length(azurerm_user_assigned_identity.workload) == 0 && length(azurerm_federated_identity_credential.workload) == 0 && output.workload_identity_client_id == null
    error_message = "Without roles no identity is created and nothing is granted."
  }
}

run "roles_require_a_namespace" {
  command = plan

  variables {
    cluster_name                       = "aks-a"
    oidc_issuer_url                    = "https://eastus2.oic.prod-aks.azure.com/t/a/"
    release_namespace                  = null
    workload_identity_role_assignments = [{ role = "Reader", scope = "/subscriptions/00000000-0000-0000-0000-000000000000" }]
  }

  expect_failures = [var.workload_identity_role_assignments]
}

run "roles_require_the_cluster_issuer" {
  command = plan

  variables {
    cluster_name                       = "aks-a"
    workload_identity_role_assignments = [{ role = "Reader", scope = "/subscriptions/00000000-0000-0000-0000-000000000000" }]
  }

  expect_failures = [var.workload_identity_role_assignments]
}

run "roles_require_an_azure_scope" {
  command = plan

  variables {
    cluster_name                       = "aks-a"
    oidc_issuer_url                    = "https://eastus2.oic.prod-aks.azure.com/t/a/"
    workload_identity_role_assignments = [{ role = "Reader", scope = "projects/my-project" }]
  }

  expect_failures = [var.workload_identity_role_assignments]
}

run "registry_only_for_built_images" {
  command = plan

  variables {
    cluster_name                        = "aks-a"
    container_registry_creation_enabled = true
    kubelet_identity_object_id          = "77777777-7777-7777-7777-777777777777"
  }

  # sha256("<subscription>/aks-rg/aks-a/shop-prod/web") starts with 4f97c2.
  assert {
    condition     = azurerm_container_registry.this[0].name == "web4f97c2" && !azurerm_container_registry.this[0].admin_enabled && !azurerm_container_registry.this[0].anonymous_pull_enabled
    error_message = "The registry is named after the workload plus a placement hash, with admin credentials and anonymous pull off."
  }

  assert {
    condition     = azurerm_role_assignment.container_registry_kubelet_pull[0].role_definition_name == "AcrPull" && azurerm_role_assignment.container_registry_kubelet_pull[0].principal_id == "77777777-7777-7777-7777-777777777777"
    error_message = "The kubelet identity must be able to pull."
  }

  assert {
    condition     = azurerm_role_assignment.container_registry_runner_push[0].role_definition_name == "AcrPush" && azurerm_role_assignment.container_registry_runner_push[0].principal_id == "22222222-2222-2222-2222-222222222222"
    error_message = "The runner identity, which builds run as, must be able to push."
  }

  assert {
    condition     = strcontains(base64decode(azurerm_container_registry_task.cleanup[0].encoded_step[0].task_content), "acr purge --filter 'web:.*' --ago 0d --keep 100 --untagged")
    error_message = "The cleanup task keeps the 100 newest tags of the workload's repository."
  }

  assert {
    condition     = output.container_registry_repository_url == "web4f97c2.azurecr.io/web"
    error_message = "The chart needs a full image path, not only the registry host."
  }
}

run "registry_name_fits_50_characters" {
  command = plan

  variables {
    name                                = "shopproductionwebfrontendwithaverylongnamexyz-1234567"
    cluster_name                        = "aks-a"
    container_registry_creation_enabled = true
    kubelet_identity_object_id          = "77777777-7777-7777-7777-777777777777"
  }

  assert {
    condition     = azurerm_container_registry.this[0].name == "shopproductionwebfrontendwithaverylongnamexy05ff5a"
    error_message = "Long names drop hyphens and are truncated so the registry name fits 50 letters and numbers."
  }
}

run "registry_requires_the_kubelet_identity" {
  command = plan

  variables {
    container_registry_creation_enabled = true
  }

  expect_failures = [azurerm_role_assignment.container_registry_kubelet_pull]
}

run "no_registry_for_registry_images" {
  command = plan

  assert {
    condition     = length(azurerm_container_registry.this) == 0 && output.container_registry_repository_url == null
    error_message = "No registry unless Ravion builds the image."
  }
}

run "external_load_balancer_reserves_a_public_ip" {
  variables {
    load_balancer_scheme               = "external"
    load_balancer_zones                = ["1", "2", "3"]
    load_balancer_source_ranges        = ["203.0.113.0/24"]
    cluster_control_plane_principal_id = "44444444-4444-4444-4444-444444444444"
  }

  assert {
    condition     = can(regex("^pip-web-[0-9a-f]{6}$", azurerm_public_ip.load_balancer[0].name)) && azurerm_public_ip.load_balancer[0].sku == "Standard" && azurerm_public_ip.load_balancer[0].allocation_method == "Static"
    error_message = "A public load balancer uses a Standard static public IP named after the workload and its placement."
  }

  assert {
    condition     = azurerm_role_assignment.load_balancer_public_ip[0].role_definition_name == "Network Contributor" && azurerm_role_assignment.load_balancer_public_ip[0].principal_id == "44444444-4444-4444-4444-444444444444"
    error_message = "The cluster's control plane identity must be able to attach the public IP."
  }

  assert {
    condition     = output.load_balancer_public_ip_name == azurerm_public_ip.load_balancer[0].name && output.load_balancer_resource_group_name == "aks-rg"
    error_message = "The chart pins its Service to the IP by name and resource group."
  }

  assert {
    condition     = output.load_balancer_url == "http://203.0.113.10"
    error_message = "Without a DNS label the URL is plain HTTP to the public IP."
  }

  assert {
    condition     = join(",", output.load_balancer_source_cidr_blocks) == "168.63.129.16/32,203.0.113.0/24"
    error_message = "The pods admit the allowed clients and Azure's health probe address."
  }
}

run "external_load_balancer_with_a_dns_label_and_port_443_uses_https" {
  variables {
    load_balancer_scheme               = "external"
    load_balancer_port                 = 443
    load_balancer_domain_name_label    = "shop-web"
    cluster_control_plane_principal_id = "44444444-4444-4444-4444-444444444444"
  }

  assert {
    condition     = output.load_balancer_url == "https://shop-web.eastus2.cloudapp.azure.com"
    error_message = "The URL must use the public IP's DNS name, and https on port 443."
  }

  assert {
    condition     = contains(output.load_balancer_source_cidr_blocks, "0.0.0.0/0")
    error_message = "Without source ranges every client reaches the pods."
  }
}

run "external_load_balancer_requires_the_control_plane_identity" {
  command = plan

  variables {
    load_balancer_scheme = "external"
  }

  expect_failures = [azurerm_role_assignment.load_balancer_public_ip]
}

run "internal_load_balancer_uses_a_static_private_ip_in_the_subnet" {
  variables {
    load_balancer_scheme             = "internal"
    load_balancer_subnet_id          = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/aks-nodes"
    cluster_node_subnet_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/aks-nodes"
    load_balancer_private_ip_address = "10.240.0.250"
  }

  assert {
    condition     = length(azurerm_public_ip.load_balancer) == 0
    error_message = "An internal load balancer reserves no public IP."
  }

  assert {
    condition     = output.load_balancer_subnet_name == "aks-nodes" && output.load_balancer_private_ip_address == "10.240.0.250" && output.load_balancer_url == "http://10.240.0.250"
    error_message = "The chart places the internal frontend in the subnet, on the static IP the URL uses."
  }
}

run "public_ip_names_differ_between_namespaces" {
  command = plan

  variables {
    load_balancer_scheme               = "external"
    cluster_name                       = "aks-a"
    release_namespace                  = "shop-staging"
    cluster_control_plane_principal_id = "44444444-4444-4444-4444-444444444444"
  }

  # sha256("<subscription>/aks-rg/aks-a/shop-staging/web") starts with bded0e;
  # shop-prod's is 4f97c2.
  assert {
    condition     = azurerm_public_ip.load_balancer[0].name == "pip-web-bded0e"
    error_message = "The same workload name in another namespace must get its own public IP name in the shared resource group."
  }
}

run "internal_load_balancer_in_the_node_subnet_needs_no_grant" {
  command = plan

  variables {
    load_balancer_scheme    = "internal"
    load_balancer_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/aks-nodes"
    cluster_node_subnet_id  = "/subscriptions/00000000-0000-0000-0000-000000000000/resourcegroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/aks-nodes"
  }

  assert {
    condition     = length(azurerm_role_assignment.load_balancer_subnet) == 0
    error_message = "rvn-aks-cluster already grants the node subnet, whatever the ID's case; a second identical grant fails in Azure."
  }
}

run "internal_load_balancer_in_another_subnet_grants_the_control_plane" {
  command = plan

  variables {
    load_balancer_scheme               = "internal"
    load_balancer_subnet_id            = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/ilb"
    cluster_node_subnet_id             = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/aks-nodes"
    cluster_control_plane_principal_id = "44444444-4444-4444-4444-444444444444"
  }

  assert {
    condition     = azurerm_role_assignment.load_balancer_subnet[0].scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/ilb" && azurerm_role_assignment.load_balancer_subnet[0].role_definition_name == "Network Contributor" && azurerm_role_assignment.load_balancer_subnet[0].principal_id == "44444444-4444-4444-4444-444444444444"
    error_message = "AKS creates the frontend in a non-node subnet as the control plane identity, which needs Network Contributor there."
  }
}

run "internal_load_balancer_in_another_subnet_requires_the_control_plane_identity" {
  command = plan

  variables {
    load_balancer_scheme    = "internal"
    load_balancer_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/ilb"
  }

  expect_failures = [azurerm_role_assignment.load_balancer_subnet]
}

run "internal_load_balancer_ip_must_be_in_the_subnet" {
  command = plan

  variables {
    load_balancer_scheme             = "internal"
    load_balancer_subnet_id          = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/aks-nodes"
    cluster_node_subnet_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network/providers/Microsoft.Network/virtualNetworks/main/subnets/aks-nodes"
    load_balancer_private_ip_address = "10.9.0.5"
  }

  expect_failures = [terraform_data.load_balancer_internal]
}

run "internal_load_balancer_without_an_address_has_no_url_yet" {
  command = plan

  variables {
    load_balancer_scheme = "internal"
  }

  assert {
    condition     = output.load_balancer_url == null && output.load_balancer_subnet_name == null
    error_message = "Azure assigns the address on the first deploy, so the URL is not known in the stack."
  }
}

run "cluster_only_has_no_load_balancer" {
  command = plan

  variables {
    kubernetes_service_enabled = true
    container_port             = 3000
  }

  assert {
    condition     = output.load_balancer_url == null && length(output.load_balancer_source_cidr_blocks) == 0 && length(azurerm_public_ip.load_balancer) == 0
    error_message = "A cluster-only workload reserves no address."
  }

  assert {
    condition     = output.service_url == "http://web.shop-prod.svc.cluster.local:3000"
    error_message = "The in-cluster URL is derived from the release identity."
  }
}

run "release_cleanup_requires_cluster_access" {
  command = plan

  variables {
    workload_release_cleanup_enabled = true
  }

  expect_failures = [terraform_data.workload_release]
}

run "release_cleanup_records_the_release" {
  command = plan

  variables {
    workload_release_cleanup_enabled = true
    cluster_name                     = "aks-a"
  }

  assert {
    condition     = terraform_data.workload_release[0].input.cluster_name == "aks-a" && terraform_data.workload_release[0].input.release_namespace == "shop-prod" && terraform_data.workload_release[0].input.client_id == "33333333-3333-3333-3333-333333333333"
    error_message = "The teardown captures the cluster, the release and the runner identity at apply time."
  }

  assert {
    condition     = terraform_data.workload_release[0].triggers_replace.public_ip_id == null
    error_message = "Without a public IP the release is not tied to one."
  }
}

run "release_cleanup_is_tied_to_the_public_ip" {
  command = plan

  variables {
    workload_release_cleanup_enabled   = true
    cluster_name                       = "aks-a"
    load_balancer_scheme               = "external"
    cluster_control_plane_principal_id = "44444444-4444-4444-4444-444444444444"
  }

  assert {
    condition     = contains(keys(terraform_data.workload_release[0].triggers_replace), "public_ip_id")
    error_message = "Removing or replacing the public IP must replace the teardown resource, so the release lets go of the IP before Azure deletes it."
  }
}
