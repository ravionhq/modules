################################################################################
# Container registry
#
# Optional. Holds this workload's container images when Ravion builds them
# (the Dockerfile and Railpack build sources). The cluster's kubelet identity
# gets AcrPull, so pods pull with no pull secret, and the runner identity gets
# AcrPush, so builds running as it push with `az acr login`. Admin
# credentials and anonymous pull stay off: every request is a Microsoft Entra
# identity authorized by a role assignment.
################################################################################

locals {
  # Registry names are global, 5-50 letters and numbers.
  container_registry_name = coalesce(
    var.container_registry_name,
    "${substr(replace(var.name, "-", ""), 0, 44)}${local.placement_hash}",
  )

  container_registry_repository = var.name
}

resource "azurerm_container_registry" "this" {
  count = var.container_registry_creation_enabled ? 1 : 0

  name                = local.container_registry_name
  resource_group_name = var.resource_group_name
  location            = var.location
  sku                 = var.container_registry_sku
  tags                = local.tags

  admin_enabled                 = false
  anonymous_pull_enabled        = false
  public_network_access_enabled = true
}

resource "azurerm_role_assignment" "container_registry_kubelet_pull" {
  count = var.container_registry_creation_enabled ? 1 : 0

  scope                = azurerm_container_registry.this[0].id
  role_definition_name = "AcrPull"
  principal_id         = var.kubelet_identity_object_id
  principal_type       = "ServicePrincipal"

  lifecycle {
    precondition {
      condition     = var.kubelet_identity_object_id != null
      error_message = "A container registry needs kubelet_identity_object_id (rvn-aks-cluster's kubelet_identity_object_id output): without AcrPull the cluster cannot pull the images it holds."
    }
  }
}

resource "azurerm_role_assignment" "container_registry_runner_push" {
  count = var.container_registry_creation_enabled && var.container_registry_runner_push_enabled ? 1 : 0

  scope                = azurerm_container_registry.this[0].id
  role_definition_name = "AcrPush"
  principal_id         = data.azurerm_client_config.current.object_id
}

# Keep the most recent tags and delete the rest, the ACR form of the ECR
# default lifecycle policy's image cap: `acr purge` runs inside the registry
# on a daily timer, so nothing outside Azure has to run it. --ago 0d makes the
# tag count, not the age, decide; --untagged also removes the manifests that
# moving tags leave behind.
resource "azurerm_container_registry_task" "cleanup" {
  count = var.container_registry_creation_enabled && var.container_registry_cleanup_enabled ? 1 : 0

  name                  = "purge-old-images"
  container_registry_id = azurerm_container_registry.this[0].id
  tags                  = local.tags

  platform {
    os = "Linux"
  }

  encoded_step {
    task_content = base64encode(yamlencode({
      version = "v1.1.0"
      steps = [{
        cmd                             = "acr purge --filter '${local.container_registry_repository}:.*' --ago 0d --keep ${var.container_registry_max_image_count} --untagged"
        disableWorkingDirectoryOverride = true
        timeout                         = 3600
      }]
    }))
  }

  timer_trigger {
    name     = "daily"
    schedule = "0 3 * * *"
    enabled  = true
  }
}
