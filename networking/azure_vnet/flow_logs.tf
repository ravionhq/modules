################################################################################
# Virtual network flow logs
################################################################################

# Flow logs are written by the region's Network Watcher to a storage account.
# Azure creates the watcher (NetworkWatcher_<region> in NetworkWatcherRG) when
# the first virtual network of a subscription is created in a region, unless
# the subscription opted out.
resource "azurerm_storage_account" "flow_logs" {
  count = var.flow_logs_enabled && var.flow_logs_storage_account_id == null ? 1 : 0

  # Storage account names are global, 3-24 lowercase letters and numbers.
  name                            = local.flow_logs_storage_account_name
  location                        = azurerm_resource_group.this.location
  resource_group_name             = azurerm_resource_group.this.name
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  tags                            = local.tags
}

resource "azurerm_network_watcher_flow_log" "this" {
  count = var.flow_logs_enabled ? 1 : 0

  name                 = "${var.name}-flow-log"
  network_watcher_name = coalesce(var.network_watcher_name, "NetworkWatcher_${var.location}")
  resource_group_name  = var.network_watcher_resource_group_name
  location             = var.location
  target_resource_id   = azurerm_virtual_network.this.id
  storage_account_id   = local.flow_logs_storage_account_id
  enabled              = true
  version              = 2
  tags                 = local.tags

  retention_policy {
    enabled = var.flow_logs_retention_days > 0
    days    = var.flow_logs_retention_days
  }
}
