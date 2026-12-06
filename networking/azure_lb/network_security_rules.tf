################################################################################
# Network security rules
################################################################################

# Passthrough load balancers deliver packets with the client's source IP to
# the backend's own address, so the backends' NSG must allow the clients.
# Azure's default rules already allow the load balancer's health probes
# (AzureLoadBalancer); the probe rule keeps them working if a custom rule
# denies other inbound traffic.

resource "azurerm_network_security_rule" "health_probe" {
  count = var.nsg_rules_creation_enabled ? 1 : 0

  name                                       = "${var.name}-allow-probe"
  description                                = "Allow load balancer health probes. Managed by Terraform (networking/azure_lb)."
  resource_group_name                        = var.network_security_group_resource_group_name
  network_security_group_name                = var.network_security_group_name
  direction                                  = "Inbound"
  access                                     = "Allow"
  priority                                   = var.nsg_rule_priority
  protocol                                   = "Tcp"
  source_port_range                          = "*"
  source_address_prefix                      = "AzureLoadBalancer"
  destination_port_range                     = tostring(var.health_probe.port)
  destination_address_prefix                 = length(var.backend_application_security_group_ids) == 0 ? "*" : null
  destination_application_security_group_ids = length(var.backend_application_security_group_ids) > 0 ? var.backend_application_security_group_ids : null
}

resource "azurerm_network_security_rule" "clients" {
  count = var.nsg_rules_creation_enabled ? 1 : 0

  name                        = "${var.name}-allow-clients"
  description                 = "Allow clients through the load balancer. Managed by Terraform (networking/azure_lb)."
  resource_group_name         = var.network_security_group_resource_group_name
  network_security_group_name = var.network_security_group_name
  direction                   = "Inbound"
  access                      = "Allow"
  priority                    = var.nsg_rule_priority + 1
  protocol                    = var.protocol == "All" ? "*" : var.protocol
  source_port_range           = "*"
  # Service tags such as Internet are only valid as a single prefix.
  source_address_prefix                      = length(local.ingress_source_address_prefixes) == 1 ? local.ingress_source_address_prefixes[0] : null
  source_address_prefixes                    = length(local.ingress_source_address_prefixes) > 1 ? local.ingress_source_address_prefixes : null
  destination_port_range                     = length(var.ports) == 0 ? "*" : null
  destination_port_ranges                    = length(var.ports) > 0 ? distinct([for port in var.ports : tostring(coalesce(port.backend_port, port.port))]) : null
  destination_address_prefix                 = length(var.backend_application_security_group_ids) == 0 ? "*" : null
  destination_application_security_group_ids = length(var.backend_application_security_group_ids) > 0 ? var.backend_application_security_group_ids : null
}
