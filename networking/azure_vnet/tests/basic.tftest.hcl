# Azure virtual network module tests — run from module root: tofu test

# Azure resource IDs are validated by the provider, so mocks return real-shaped IDs.
mock_provider "azurerm" {
  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network"
    }
  }

  mock_resource "azurerm_virtual_network" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod"
    }
  }

  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod/subnets/acme-prod-private"
    }
  }

  mock_resource "azurerm_public_ip" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/publicIPAddresses/acme-prod-nat-0"
    }
  }

  mock_resource "azurerm_nat_gateway" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/natGateways/acme-prod-nat"
    }
  }

  mock_resource "azurerm_network_security_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/networkSecurityGroups/acme-prod-private-nsg"
    }
  }

  mock_resource "azurerm_application_security_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/applicationSecurityGroups/acme-prod-ssh"
    }
  }

  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/privateDnsZones/privatelink.blob.core.windows.net"
    }
  }

  mock_resource "azurerm_storage_account" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Storage/storageAccounts/flowlogs0123456789abcdef"
    }
  }
}

variables {
  name                  = "acme-prod"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus"
}

run "default_address_plan" {
  command = plan

  assert {
    condition = (
      azurerm_subnet.this["private"].address_prefixes[0] == "10.0.0.0/18" &&
      azurerm_subnet.this["public"].address_prefixes[0] == "10.0.64.0/20" &&
      azurerm_subnet.this["database"].address_prefixes[0] == "10.0.80.0/20" &&
      azurerm_subnet.this["private-endpoints"].address_prefixes[0] == "10.0.96.0/20"
    )
    error_message = "The subnets should follow the default address plan."
  }

  assert {
    condition     = azurerm_resource_group.this.name == "acme-prod-network" && azurerm_virtual_network.this.name == "acme-prod"
    error_message = "The resource group and network should be named after the network."
  }

  assert {
    condition     = one(azurerm_subnet.this["database"].delegation).service_delegation[0].name == "Microsoft.DBforPostgreSQL/flexibleServers"
    error_message = "The database subnet should be delegated to PostgreSQL flexible servers by default."
  }

  assert {
    condition     = alltrue([for subnet in azurerm_subnet.this : subnet.default_outbound_access_enabled == false])
    error_message = "No subnet should have default outbound access."
  }

  assert {
    condition     = length(azurerm_nat_gateway.this) == 1 && length(azurerm_public_ip.nat) == 1 && length(azurerm_nat_gateway_public_ip_association.this) == 1
    error_message = "One NAT gateway with one static public IP should be created by default."
  }

  assert {
    condition     = toset(keys(azurerm_subnet_nat_gateway_association.this)) == toset(["public", "private"])
    error_message = "The NAT gateway should serve the public and private subnets only."
  }

  assert {
    condition     = length(azurerm_network_security_group.this) == 4 && length(azurerm_subnet_network_security_group_association.this) == 4
    error_message = "Every subnet should get its own NSG."
  }

  assert {
    condition     = length(azurerm_private_dns_zone.this) == 5 && azurerm_private_dns_zone_virtual_network_link.this["privatelink.blob.core.windows.net"].registration_enabled == false
    error_message = "The default Private Link zones should be created and linked."
  }

  assert {
    condition     = azurerm_subnet.this["private-endpoints"].private_endpoint_network_policies == "Enabled"
    error_message = "NSGs should apply to private endpoints."
  }

  assert {
    condition     = length(azurerm_network_watcher_flow_log.this) == 0 && output.flow_log_id == null
    error_message = "Flow logs should be off by default."
  }
}

run "small_address_space" {
  command = plan

  variables {
    vnet_cidr = "172.16.4.0/22"
  }

  assert {
    condition = (
      azurerm_subnet.this["private"].address_prefixes[0] == "172.16.4.0/24" &&
      azurerm_subnet.this["public"].address_prefixes[0] == "172.16.5.0/26" &&
      azurerm_subnet.this["private-endpoints"].address_prefixes[0] == "172.16.5.128/26"
    )
    error_message = "A /22 should split into a /24 private subnet and /26 tier subnets."
  }
}

run "supplied_nat_addresses_and_optional_tiers_off" {
  command = plan

  variables {
    public_subnet_enabled     = false
    database_subnet_enabled   = false
    private_endpoints_enabled = false
    nat_public_ip_ids = [
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ips/providers/Microsoft.Network/publicIPAddresses/partner-1",
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ips/providers/Microsoft.Network/publicIPAddresses/partner-2",
    ]
  }

  assert {
    condition     = length(azurerm_public_ip.nat) == 0 && length(azurerm_nat_gateway_public_ip_association.this) == 2
    error_message = "Supplied addresses should be associated instead of creating new ones."
  }

  assert {
    condition     = keys(azurerm_subnet.this) == ["private"] && keys(azurerm_subnet_nat_gateway_association.this) == ["private"]
    error_message = "Only the private subnet should exist and use the NAT gateway."
  }

  assert {
    condition     = output.public_subnet_id == null && output.private_endpoints_subnet_id == null && length(azurerm_private_dns_zone.this) == 0
    error_message = "Disabled tiers should output null and create no private DNS zones."
  }
}

run "nat_needs_an_address" {
  command = plan

  variables {
    nat_public_ip_count = 0
  }

  expect_failures = [azurerm_nat_gateway.this]
}

run "everything_optional_disabled" {
  command = plan

  variables {
    nat_enabled                = false
    private_endpoints_enabled  = false
    database_subnet_delegation = "none"
  }

  assert {
    condition     = length(azurerm_nat_gateway.this) == 0 && length(azurerm_subnet_nat_gateway_association.this) == 0 && output.nat_gateway_id == null
    error_message = "No NAT gateway should be created."
  }

  assert {
    condition     = length(azurerm_subnet.this["database"].delegation) == 0
    error_message = "The database subnet should have no delegation."
  }
}

run "security_rules_and_application_security_groups" {
  command = plan

  variables {
    application_security_groups = ["ssh"]
    security_rules = {
      bastion-ssh = {
        priority                                = 200
        ports                                   = ["22"]
        source_address_prefixes                 = ["203.0.113.0/24"]
        destination_application_security_groups = ["ssh"]
        subnets                                 = ["private"]
      }
      https = {
        priority                = 210
        ports                   = ["443"]
        source_address_prefixes = ["Internet"]
      }
      partners = {
        priority                = 220
        ports                   = ["8443"]
        source_address_prefixes = ["203.0.113.0/24", "198.51.100.7"]
        subnets                 = ["public"]
      }
    }
  }

  assert {
    condition     = azurerm_application_security_group.this["ssh"].name == "acme-prod-ssh"
    error_message = "The application security group should be named after the network."
  }

  assert {
    condition     = toset(keys(azurerm_network_security_rule.this)) == toset(["private/bastion-ssh", "public/https", "private/https", "public/partners"])
    error_message = "Each rule should be added to the NSG of each of its subnets."
  }

  assert {
    condition = (
      azurerm_network_security_rule.this["private/bastion-ssh"].destination_port_ranges == toset(["22"]) &&
      azurerm_network_security_rule.this["private/bastion-ssh"].destination_address_prefix == null &&
      azurerm_network_security_rule.this["public/https"].destination_address_prefix == "*"
    )
    error_message = "Rules should target the application security group or any destination."
  }

  assert {
    condition = (
      azurerm_network_security_rule.this["public/https"].source_address_prefix == "Internet" &&
      azurerm_network_security_rule.this["public/https"].source_address_prefixes == null &&
      azurerm_network_security_rule.this["private/bastion-ssh"].source_address_prefix == "203.0.113.0/24" &&
      azurerm_network_security_rule.this["public/partners"].source_address_prefix == null &&
      azurerm_network_security_rule.this["public/partners"].source_address_prefixes == toset(["203.0.113.0/24", "198.51.100.7"])
    )
    error_message = "A single prefix or service tag should use the singular field, several prefixes the plural one."
  }
}

run "security_rule_rejects_service_tag_in_a_list" {
  command = plan

  variables {
    security_rules = {
      bad = {
        priority                = 200
        source_address_prefixes = ["Internet", "203.0.113.0/24"]
      }
    }
  }

  expect_failures = [var.security_rules]
}

run "security_rule_rejects_outbound_without_destination" {
  command = plan

  variables {
    security_rules = {
      bad = {
        direction = "Outbound"
        priority  = 200
        ports     = ["443"]
      }
    }
  }

  expect_failures = [var.security_rules]
}

run "security_rule_rejects_unknown_application_security_group" {
  command = plan

  variables {
    security_rules = {
      ssh = {
        priority                                = 200
        source_address_prefixes                 = ["203.0.113.0/24"]
        destination_application_security_groups = ["missing"]
      }
    }
  }

  expect_failures = [azurerm_network_security_rule.this]
}

run "flow_logs_and_peering" {
  command = plan

  variables {
    flow_logs_enabled = true
    vnet_peerings = {
      hub = {
        remote_virtual_network_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/hub/providers/Microsoft.Network/virtualNetworks/hub"
      }
    }
  }

  assert {
    condition = (
      azurerm_network_watcher_flow_log.this[0].network_watcher_name == "NetworkWatcher_eastus" &&
      azurerm_network_watcher_flow_log.this[0].resource_group_name == "NetworkWatcherRG" &&
      length(azurerm_storage_account.flow_logs) == 1 &&
      length(azurerm_storage_account.flow_logs[0].name) <= 24
    )
    error_message = "Flow logs should use the region's Network Watcher and a storage account the module creates."
  }

  assert {
    condition     = azurerm_virtual_network_peering.this["hub"].name == "acme-prod-hub" && azurerm_virtual_network_peering.this["hub"].allow_virtual_network_access
    error_message = "The peering should be named after the network."
  }
}
