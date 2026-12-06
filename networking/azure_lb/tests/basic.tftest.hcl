# Azure load balancer module tests — run from module root: tofu test

# Azure resource IDs are validated by the provider, so mocks return real-shaped IDs.
mock_provider "azurerm" {
  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/game-lb"
    }
  }

  mock_resource "azurerm_public_ip" {
    defaults = {
      id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/game-lb/providers/Microsoft.Network/publicIPAddresses/game-ip"
      ip_address = "203.0.113.10"
    }
  }

  mock_resource "azurerm_lb" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/game-lb/providers/Microsoft.Network/loadBalancers/game"
    }
  }

  mock_resource "azurerm_lb_backend_address_pool" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/game-lb/providers/Microsoft.Network/loadBalancers/game/backendAddressPools/game-backend"
    }
  }

  mock_resource "azurerm_lb_probe" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/game-lb/providers/Microsoft.Network/loadBalancers/game/probes/game-probe"
    }
  }

  mock_data "azurerm_public_ip" {
    defaults = {
      ip_address = "198.51.100.7"
    }
  }
}

variables {
  name                                       = "game"
  azure_subscription_id                      = "00000000-0000-0000-0000-000000000000"
  location                                   = "eastus"
  protocol                                   = "Udp"
  ports                                      = [{ port = 7777 }]
  network_security_group_name                = "acme-prod-public-nsg"
  network_security_group_resource_group_name = "acme-prod-network"
  health_probe = {
    port = 8080
  }
}

run "public_udp" {
  command = plan

  assert {
    condition     = azurerm_lb.this.sku == "Standard" && azurerm_public_ip.this[0].sku == "Standard" && azurerm_public_ip.this[0].allocation_method == "Static"
    error_message = "A Standard load balancer with a static Standard public IP should be created."
  }

  assert {
    condition     = output.ip_address == "203.0.113.10"
    error_message = "The created public IP address should be output."
  }

  assert {
    condition = (
      azurerm_lb_rule.this["7777"].protocol == "Udp" &&
      azurerm_lb_rule.this["7777"].frontend_port == 7777 &&
      azurerm_lb_rule.this["7777"].backend_port == 7777 &&
      azurerm_lb_rule.this["7777"].floating_ip_enabled == false &&
      azurerm_lb_rule.this["7777"].disable_outbound_snat == true &&
      azurerm_lb_rule.this["7777"].tcp_reset_enabled == false
    )
    error_message = "The UDP rule should pass the port through with floating IP and outbound SNAT off."
  }

  assert {
    condition     = azurerm_lb_probe.this.protocol == "Tcp" && azurerm_lb_probe.this.port == 8080 && azurerm_lb_probe.this.request_path == null
    error_message = "The probe should check TCP port 8080."
  }

  assert {
    condition = (
      azurerm_network_security_rule.health_probe[0].source_address_prefix == "AzureLoadBalancer" &&
      azurerm_network_security_rule.health_probe[0].destination_port_range == "8080" &&
      azurerm_network_security_rule.clients[0].protocol == "Udp" &&
      azurerm_network_security_rule.clients[0].destination_port_ranges == toset(["7777"]) &&
      azurerm_network_security_rule.clients[0].source_address_prefix == "Internet" &&
      azurerm_network_security_rule.clients[0].source_address_prefixes == null &&
      azurerm_network_security_rule.clients[0].priority == 1001
    )
    error_message = "The NSG should allow probes from AzureLoadBalancer and UDP clients from the internet on the backend port."
  }
}

run "port_mapping_and_existing_public_ip" {
  command = plan

  variables {
    protocol     = "Tcp"
    ports        = [{ port = 443, backend_port = 8443 }, { port = 80, backend_port = 8080 }]
    public_ip_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ips/providers/Microsoft.Network/publicIPAddresses/partner"

    ingress_source_address_prefixes = ["203.0.113.0/24", "198.51.100.7"]
  }

  assert {
    condition     = length(azurerm_public_ip.this) == 0 && output.ip_address == "198.51.100.7"
    error_message = "The existing public IP should be used and output."
  }

  assert {
    condition     = azurerm_lb_rule.this["443"].backend_port == 8443 && azurerm_lb_rule.this["443"].tcp_reset_enabled
    error_message = "The frontend port should map to its backend port."
  }

  assert {
    condition     = azurerm_network_security_rule.clients[0].destination_port_ranges == toset(["8443", "8080"])
    error_message = "The NSG should allow the backend ports, which is where passthrough traffic arrives."
  }

  assert {
    condition = (
      azurerm_network_security_rule.clients[0].source_address_prefix == null &&
      azurerm_network_security_rule.clients[0].source_address_prefixes == toset(["203.0.113.0/24", "198.51.100.7"])
    )
    error_message = "Several client ranges should go into the plural source prefixes."
  }
}

run "service_tag_must_be_the_only_ingress_source" {
  command = plan

  variables {
    protocol                        = "Tcp"
    ports                           = [{ port = 443 }]
    ingress_source_address_prefixes = ["Internet", "203.0.113.0/24"]
  }

  expect_failures = [var.ingress_source_address_prefixes]
}

run "internal_needs_subnet" {
  command = plan

  variables {
    internal_load_balancer_enabled = true
  }

  expect_failures = [azurerm_lb.this]
}

run "internal_ha_ports" {
  command = plan

  variables {
    internal_load_balancer_enabled = true
    subnet_id                      = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod/subnets/acme-prod-private"
    private_ip_address             = "10.0.0.10"
    protocol                       = "All"
    ports                          = []
  }

  assert {
    condition = (
      length(azurerm_public_ip.this) == 0 &&
      one(azurerm_lb.this.frontend_ip_configuration).private_ip_address_allocation == "Static" &&
      one(azurerm_lb.this.frontend_ip_configuration).private_ip_address == "10.0.0.10"
    )
    error_message = "An internal load balancer should take a static private IP address from the subnet."
  }

  assert {
    condition = (
      keys(azurerm_lb_rule.this) == ["ha-ports"] &&
      azurerm_lb_rule.this["ha-ports"].protocol == "All" &&
      azurerm_lb_rule.this["ha-ports"].frontend_port == 0 &&
      azurerm_lb_rule.this["ha-ports"].disable_outbound_snat == null
    )
    error_message = "Protocol All should create one HA ports rule."
  }

  assert {
    condition = (
      azurerm_network_security_rule.clients[0].protocol == "*" &&
      azurerm_network_security_rule.clients[0].destination_port_range == "*" &&
      azurerm_network_security_rule.clients[0].source_address_prefix == "VirtualNetwork"
    )
    error_message = "The NSG should allow all protocols from the virtual network."
  }
}

run "all_protocols_rejects_ports" {
  command = plan

  variables {
    protocol = "All"
  }

  expect_failures = [var.ports]
}

run "ha_ports_rejected_on_public" {
  command = plan

  variables {
    protocol = "All"
    ports    = []
  }

  expect_failures = [azurerm_lb.this]
}

run "nsg_rules_need_nsg" {
  command = plan

  variables {
    network_security_group_name = null
  }

  expect_failures = [var.network_security_group_name]
}

run "nsg_rules_disabled_and_ip_backends" {
  command = plan

  variables {
    nsg_rules_creation_enabled  = false
    network_security_group_name = null
    virtual_network_id          = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod"
    backend_addresses           = [{ name = "vm-1", ip_address = "10.0.0.4" }]
  }

  assert {
    condition     = length(azurerm_network_security_rule.health_probe) == 0 && length(output.security_rule_names) == 0
    error_message = "No NSG rules should be created."
  }

  assert {
    condition     = azurerm_lb_backend_address_pool_address.this["vm-1"].ip_address == "10.0.0.4"
    error_message = "IP-based backends should join the pool."
  }
}
