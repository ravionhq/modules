################################################################################
# Compute Gallery and image definition
################################################################################

# Deploys add one image version to the image definition per release. Terraform
# manages neither the versions nor their replicas.
resource "azurerm_shared_image_gallery" "this" {
  name                = local.gallery_name
  resource_group_name = azurerm_resource_group.this.name
  location            = var.location
  description         = "Images built by the ${var.name} image deploys."
  tags                = local.tags
}

# Generalized Linux images: each build deprovisions the builder VM's agent and
# generalizes it before the version is captured.
resource "azurerm_shared_image" "this" {
  name                                = var.name
  gallery_name                        = azurerm_shared_image_gallery.this.name
  resource_group_name                 = azurerm_resource_group.this.name
  location                            = var.location
  description                         = var.image_description
  os_type                             = "Linux"
  specialized                         = false
  hyper_v_generation                  = var.hyper_v_generation
  architecture                        = var.architecture
  trusted_launch_supported            = var.trusted_launch_supported
  accelerated_network_support_enabled = var.accelerated_network_support_enabled
  disk_controller_type_nvme_enabled   = var.disk_controller_type_nvme_enabled
  tags                                = local.tags

  identifier {
    publisher = local.image_identifier.publisher
    offer     = local.image_identifier.offer
    sku       = local.image_identifier.sku
  }

  lifecycle {
    precondition {
      condition     = !var.trusted_launch_supported || var.hyper_v_generation == "V2"
      error_message = "Trusted launch needs hyper_v_generation V2."
    }
  }
}

# Lets other identities, such as those of other subscriptions or tenants,
# create VMs from the image versions.
resource "azurerm_role_assignment" "image_readers" {
  for_each = toset(var.image_reader_principal_ids)

  scope                = azurerm_shared_image.this.id
  role_definition_name = "Reader"
  principal_id         = each.value
}
