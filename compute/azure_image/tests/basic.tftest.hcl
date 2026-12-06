# Azure image module tests — run from module root: tofu test
# The component scripts themselves are run by test_component_scripts.py.

# Azure resource IDs are validated by the provider, so mocks return real-shaped IDs.
mock_provider "azurerm" {
  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/app-image-image"
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/app-image-image/providers/Microsoft.ManagedIdentity/userAssignedIdentities/app-image-builder"
      client_id    = "11111111-1111-1111-1111-111111111111"
      principal_id = "22222222-2222-2222-2222-222222222222"
    }
  }

  mock_resource "azurerm_storage_account" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/app-image-image/providers/Microsoft.Storage/storageAccounts/appimage0123456789ab"
    }
  }

  mock_resource "azurerm_storage_container" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/app-image-image/providers/Microsoft.Storage/storageAccounts/appimage0123456789ab/blobServices/default/containers/components"
    }
  }

  mock_resource "azurerm_shared_image_gallery" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/app-image-image/providers/Microsoft.Compute/galleries/app_image"
    }
  }

  mock_resource "azurerm_shared_image" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/app-image-image/providers/Microsoft.Compute/galleries/app_image/images/app-image"
    }
  }

  override_data {
    target = data.azurerm_subnet.this
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod/subnets/acme-prod-private"
    }
  }
}

variables {
  name                  = "app-image"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus"
  subnet_id             = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod/subnets/acme-prod-private"
  components = [
    {
      name = "app"
      parameter_definitions = [
        { name = "Version", value = "v1.2.3" },
        { name = "Channel", default = "stable" },
        { name = "Blank", value = "  " },
      ]
      build_steps = [{ name = "Install", commands = ["echo install"] }]
    },
    {
      name       = "checks"
      test_steps = [{ name = "Runs", commands = ["app --version"], timeout_seconds = 600 }]
    },
  ]
}

run "defaults" {
  command = apply

  assert {
    condition     = azurerm_resource_group.this.name == "app-image-image" && azurerm_resource_group.this.location == "eastus"
    error_message = "Without a resource_group_name, the module should create <name>-image in the region."
  }

  assert {
    condition     = azurerm_user_assigned_identity.builder.name == "app-image-builder"
    error_message = "The builder identity should be named <name>-builder."
  }

  assert {
    condition     = can(regex("^appimage[0-9a-f]{12}$", azurerm_storage_account.components.name))
    error_message = "The component storage account should be the name without hyphens and a hash of the subscription, resource group and name."
  }

  assert {
    condition = (
      !azurerm_storage_account.components.allow_nested_items_to_be_public &&
      azurerm_storage_account.components.min_tls_version == "TLS1_2" &&
      azurerm_storage_account.components.https_traffic_only_enabled &&
      azurerm_storage_account.components.blob_properties[0].versioning_enabled &&
      azurerm_storage_container.components.container_access_type == "private"
    )
    error_message = "The component storage should be private, TLS 1.2 only and versioned."
  }

  assert {
    condition     = azurerm_storage_management_policy.components.rule[0].actions[0].version[0].delete_after_days_since_creation == 30
    error_message = "Earlier component script versions should be kept for 30 days by default."
  }

  assert {
    condition     = azurerm_storage_management_policy.components.rule[0].filters[0].prefix_match == toset(["components/components/"])
    error_message = "The retention rule should apply to the component scripts only."
  }

  assert {
    condition     = [for ref in output.component_refs : ref.name] == ["app", "checks"]
    error_message = "component_refs should list the components in run order."
  }

  assert {
    condition     = can(regex("^components/app-[0-9a-f]{16}\\.sh$", azurerm_storage_blob.components["app"].name))
    error_message = "A component should be stored under a name made from its script's hash."
  }

  assert {
    condition     = output.component_refs[0].sha256 == sha256(azurerm_storage_blob.components["app"].source_content)
    error_message = "component_refs should carry the sha256 of the stored script."
  }

  assert {
    condition     = output.component_refs[0].parameters == { Version = "v1.2.3" }
    error_message = "Only parameters with a value should be passed by default; a blank value is unset."
  }

  assert {
    condition     = strcontains(local.component_scripts["checks"], "run_step test 'Runs' 600 '${base64encode("app --version")}'")
    error_message = "A test step should run with its timeout."
  }

  assert {
    condition = (
      azurerm_role_assignment.builder_components.role_definition_name == "Storage Blob Data Reader" &&
      azurerm_role_assignment.builder_components.scope == azurerm_storage_container.components.id &&
      azurerm_role_assignment.builder_components.principal_id == "22222222-2222-2222-2222-222222222222"
    )
    error_message = "The builder identity should read the component container and nothing wider."
  }

  assert {
    condition     = length(azurerm_role_assignment.builder) == 0 && length(azurerm_role_assignment.builder_readers) == 0 && length(azurerm_role_assignment.deployers) == 0 && length(azurerm_role_assignment.image_readers) == 0
    error_message = "No extra grants should be made by default."
  }

  assert {
    condition     = azurerm_shared_image_gallery.this.name == "app_image"
    error_message = "The gallery name should be the name with underscores for hyphens."
  }

  assert {
    condition = (
      azurerm_shared_image.this.name == "app-image" &&
      azurerm_shared_image.this.os_type == "Linux" &&
      !azurerm_shared_image.this.specialized &&
      azurerm_shared_image.this.hyper_v_generation == "V2" &&
      azurerm_shared_image.this.architecture == "x64" &&
      azurerm_shared_image.this.trusted_launch_supported &&
      azurerm_shared_image.this.accelerated_network_support_enabled
    )
    error_message = "The image definition should hold generalized Gen2 x64 Linux images that support Trusted Launch and accelerated networking."
  }

  assert {
    condition = (
      azurerm_shared_image.this.identifier[0].publisher == "ravion" &&
      azurerm_shared_image.this.identifier[0].offer == "app-image" &&
      azurerm_shared_image.this.identifier[0].sku == "linux"
    )
    error_message = "The image definition should be identified as ravion / <name> / linux by default."
  }

  assert {
    condition     = output.subnet_id == var.subnet_id && output.virtual_network_name == "acme-prod"
    error_message = "Builds should join the given subnet."
  }

  assert {
    condition     = output.tags["Module"] == "compute/azure_image" && output.tags["ManagedBy"] == "terraform"
    error_message = "Image versions should carry the module's tags."
  }

  assert {
    condition     = output.builder_identity_client_id == "11111111-1111-1111-1111-111111111111"
    error_message = "The deploy needs the builder identity's client ID to download the component scripts."
  }
}

run "blobs_are_named_by_their_script" {
  command = plan

  assert {
    condition = alltrue([
      for name in ["app", "checks"] :
      azurerm_storage_blob.components[name].name == "components/${name}-${substr(sha256(azurerm_storage_blob.components[name].source_content), 0, 16)}.sh"
    ])
    error_message = "Each blob should be named by its script's hash, so a changed component is a new blob and an unchanged one keeps its own."
  }
}

run "one_character_resource_group_name" {
  command = plan

  variables {
    resource_group_name = "a"
  }

  assert {
    condition     = azurerm_resource_group.this.name == "a"
    error_message = "A one-character resource_group_name should be accepted."
  }
}

run "long_name_and_grants" {
  command = apply

  variables {
    name                     = "a-very-long-image-builder-name-012345678"
    resource_group_name      = "images"
    component_retention_days = 7
    tags                     = { Team = "Platform Team" }
    image_identifier         = { publisher = "acme", offer = "app", sku = "24_04" }
    builder_role_assignments = [
      { role_definition_name = "AcrPull", scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/registry/providers/Microsoft.ContainerRegistry/registries/acme" },
    ]
    builder_storage_container_ids = [
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/releases/providers/Microsoft.Storage/storageAccounts/acmereleases/blobServices/default/containers/releases",
    ]
    deployer_principal_ids     = ["33333333-3333-3333-3333-333333333333"]
    image_reader_principal_ids = ["44444444-4444-4444-4444-444444444444"]
  }

  assert {
    condition     = azurerm_resource_group.this.name == "images"
    error_message = "A given resource_group_name should be used."
  }

  assert {
    condition     = can(regex("^averylongima[0-9a-f]{12}$", azurerm_storage_account.components.name))
    error_message = "A long name should be cut to keep the storage account name within 24 characters."
  }

  assert {
    condition     = azurerm_shared_image_gallery.this.name == "a_very_long_image_builder_name_012345678"
    error_message = "The gallery should be named after the whole name."
  }

  assert {
    condition     = azurerm_role_assignment.builder["AcrPull|/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/registry/providers/Microsoft.ContainerRegistry/registries/acme"].principal_id == "22222222-2222-2222-2222-222222222222"
    error_message = "Extra builder roles should be granted to the builder identity at their scope."
  }

  assert {
    condition     = azurerm_role_assignment.builder_readers["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/releases/providers/Microsoft.Storage/storageAccounts/acmereleases/blobServices/default/containers/releases"].role_definition_name == "Storage Blob Data Reader"
    error_message = "The builder should read the named containers."
  }

  assert {
    condition = (
      azurerm_role_assignment.deployers["33333333-3333-3333-3333-333333333333"].role_definition_name == "Managed Identity Operator" &&
      azurerm_role_assignment.deployers["33333333-3333-3333-3333-333333333333"].scope == azurerm_user_assigned_identity.builder.id
    )
    error_message = "Deployers should be able to attach the builder identity, and only it."
  }

  assert {
    condition = (
      azurerm_role_assignment.image_readers["44444444-4444-4444-4444-444444444444"].role_definition_name == "Reader" &&
      azurerm_role_assignment.image_readers["44444444-4444-4444-4444-444444444444"].scope == azurerm_shared_image.this.id
    )
    error_message = "Image readers should read the image definition only."
  }

  assert {
    condition     = azurerm_storage_management_policy.components.rule[0].actions[0].version[0].delete_after_days_since_creation == 7
    error_message = "component_retention_days should set how long earlier script versions are kept."
  }

  assert {
    condition     = azurerm_shared_image.this.identifier[0].publisher == "acme" && azurerm_shared_image.this.identifier[0].sku == "24_04"
    error_message = "A given image_identifier should be used."
  }

  assert {
    condition     = output.tags["Team"] == "Platform Team" && output.tags["Module"] == "compute/azure_image"
    error_message = "Tags should be merged with the module's, as given."
  }
}

run "rejects_a_subnet_of_another_subscription" {
  command = plan

  variables {
    subnet_id = "/subscriptions/99999999-9999-9999-9999-999999999999/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod/subnets/acme-prod-private"
  }

  expect_failures = [data.azurerm_subnet.this]
}

run "rejects_a_subnet_that_is_not_a_subnet_id" {
  command = plan

  variables {
    subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod"
  }

  expect_failures = [var.subnet_id]
}

run "rejects_trusted_launch_on_gen1" {
  command = plan

  variables {
    hyper_v_generation = "V1"
  }

  expect_failures = [azurerm_shared_image.this]
}

run "rejects_a_component_without_steps" {
  command = plan

  variables {
    components = [{ name = "empty" }]
  }

  expect_failures = [var.components]
}

run "rejects_a_parameter_that_is_not_a_shell_name" {
  command = plan

  variables {
    components = [{
      name                  = "app"
      parameter_definitions = [{ name = "Release-Version" }]
      build_steps           = [{ name = "Install", commands = ["true"] }]
    }]
  }

  expect_failures = [var.components]
}

run "rejects_duplicate_components" {
  command = plan

  variables {
    components = [
      { name = "app", build_steps = [{ name = "A", commands = ["true"] }] },
      { name = "app", build_steps = [{ name = "B", commands = ["true"] }] },
    ]
  }

  expect_failures = [var.components]
}

run "rejects_duplicate_steps_in_a_phase" {
  command = plan

  variables {
    components = [{
      name        = "app"
      build_steps = [{ name = "A", commands = ["true"] }, { name = "A", commands = ["false"] }]
    }]
  }

  expect_failures = [var.components]
}

run "rejects_a_fractional_timeout" {
  command = plan

  variables {
    components = [{
      name        = "app"
      build_steps = [{ name = "A", commands = ["true"], timeout_seconds = 0.5 }]
    }]
  }

  expect_failures = [var.components]
}
