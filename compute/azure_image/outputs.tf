output "name" {
  description = "Name prefix of the builder and test VMs each deploy creates."
  value       = var.name
}

output "azure_subscription_id" {
  description = "Subscription images are built and stored in."
  value       = var.azure_subscription_id
}

output "location" {
  description = "Region of the gallery and of the builder and test VMs."
  value       = var.location
}

output "resource_group_name" {
  description = "Resource group of the gallery and of the builder and test VMs."
  value       = azurerm_resource_group.this.name
}

output "tags" {
  description = "Tags every image version a deploy creates carries."
  value       = local.tags
}

output "builder_identity_id" {
  description = "Resource ID of the user-assigned managed identity the builder and test VMs run as."
  value       = azurerm_user_assigned_identity.builder.id
}

output "builder_identity_client_id" {
  description = "Client ID of the builder identity, which Run Command uses to download the component scripts."
  value       = azurerm_user_assigned_identity.builder.client_id
}

output "builder_identity_principal_id" {
  description = "Object ID of the builder identity, for role assignments made elsewhere."
  value       = azurerm_user_assigned_identity.builder.principal_id
}

output "component_storage_account" {
  description = "Name of the storage account holding the component scripts."
  value       = azurerm_storage_account.components.name
}

output "component_container" {
  description = "Name of the blob container holding the component scripts."
  value       = azurerm_storage_container.components.name
}

output "component_refs" {
  description = "Every component in run order, as {name, url, sha256, parameters}. A build downloads url, or the newest earlier version of that blob once an apply has removed it, and checks sha256; parameters are the values each deploy passes unless it overrides them."
  value = [
    for c in var.components : {
      name   = c.name
      url    = azurerm_storage_blob.components[c.name].url
      sha256 = local.component_blobs[c.name].sha256
      parameters = {
        for p in c.parameter_definitions : p.name => p.value
        if try(trimspace(p.value), "") != ""
      }
    }
  ]
}

output "gallery_name" {
  description = "Name of the Azure Compute Gallery the image versions are stored in."
  value       = azurerm_shared_image_gallery.this.name
}

output "gallery_id" {
  description = "Resource ID of the Azure Compute Gallery."
  value       = azurerm_shared_image_gallery.this.id
}

output "image_definition_name" {
  description = "Name of the image definition each deploy adds a version to."
  value       = azurerm_shared_image.this.name
}

output "image_definition_id" {
  description = "Resource ID of the image definition. A VM created from it boots its newest version that is not excluded from latest, that is, the newest published one."
  value       = azurerm_shared_image.this.id
}

output "image_definition" {
  description = "Features of the image definition a builder VM must match, as {hyper_v_generation, architecture, trusted_launch_supported}."
  value = {
    hyper_v_generation       = azurerm_shared_image.this.hyper_v_generation
    architecture             = azurerm_shared_image.this.architecture
    trusted_launch_supported = azurerm_shared_image.this.trusted_launch_supported
  }
}

output "subnet_id" {
  description = "Resource ID of the subnet the builder and test VMs join."
  value       = data.azurerm_subnet.this.id
}

output "virtual_network_name" {
  description = "Name of the virtual network of that subnet."
  value       = data.azurerm_subnet.this.virtual_network_name
}

output "module_instance_id" {
  description = "Id of the Ravion module instance these resources belong to, for a reference that names this module."
  value       = var.module_instance_id
}
