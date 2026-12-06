################################################################################
# Component storage
################################################################################

# Holds the component scripts builds download. Blob versioning keeps a script a
# newer apply removed readable by its version ID, so a build that started
# before the apply still finishes with the script it was given.
resource "azurerm_storage_account" "components" {
  name                             = local.component_storage_account_name
  resource_group_name              = azurerm_resource_group.this.name
  location                         = var.location
  account_kind                     = "StorageV2"
  account_tier                     = "Standard"
  account_replication_type         = "LRS"
  min_tls_version                  = "TLS1_2"
  https_traffic_only_enabled       = true
  allow_nested_items_to_be_public  = false
  cross_tenant_replication_enabled = false
  tags                             = local.tags

  blob_properties {
    versioning_enabled = true
  }
}

resource "azurerm_storage_container" "components" {
  name                  = "components"
  storage_account_id    = azurerm_storage_account.components.id
  container_access_type = "private"
}

# Azure ages a previous version from when its content was first written, not
# from when it was replaced.
resource "azurerm_storage_management_policy" "components" {
  storage_account_id = azurerm_storage_account.components.id

  rule {
    name    = "expire-replaced-components"
    enabled = true

    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["${azurerm_storage_container.components.name}/components/"]
    }

    actions {
      version {
        delete_after_days_since_creation = var.component_retention_days
      }
    }
  }
}

resource "azurerm_storage_blob" "components" {
  for_each = local.component_blobs

  name                 = each.value.blob
  storage_container_id = azurerm_storage_container.components.id
  type                 = "Block"
  source_content       = local.component_scripts[each.key]
  content_type         = "text/x-shellscript"
}
