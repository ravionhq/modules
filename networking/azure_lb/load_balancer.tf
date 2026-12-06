################################################################################
# Load balancer
################################################################################

# Standard Load Balancers pass packets through with the client's source IP,
# like GCP passthrough Network Load Balancers.
resource "azurerm_lb" "this" {
  name                = var.name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "Standard"
  tags                = local.tags

  frontend_ip_configuration {
    name                          = local.frontend_name
    public_ip_address_id          = var.internal_load_balancer_enabled ? null : local.public_ip_id
    subnet_id                     = var.internal_load_balancer_enabled ? var.subnet_id : null
    private_ip_address_allocation = var.internal_load_balancer_enabled ? (var.private_ip_address == null ? "Dynamic" : "Static") : null
    private_ip_address            = var.internal_load_balancer_enabled ? var.private_ip_address : null
    zones                         = var.internal_load_balancer_enabled && length(var.zones) > 0 ? var.zones : null
  }

  lifecycle {
    precondition {
      condition     = !var.internal_load_balancer_enabled || var.subnet_id != null
      error_message = "subnet_id is required for an internal load balancer."
    }
    precondition {
      condition     = var.internal_load_balancer_enabled || length(var.ports) > 0
      error_message = "HA ports (protocol All with no ports) are only supported on internal load balancers; list ports for a public one."
    }
  }
}

################################################################################
# Backend pool
################################################################################

# Workload modules add VM network interfaces or scale sets to the pool through
# backend_address_pool_id. IP-based backends can be listed here instead.
resource "azurerm_lb_backend_address_pool" "this" {
  name            = "${var.name}-backend"
  loadbalancer_id = azurerm_lb.this.id
}

resource "azurerm_lb_backend_address_pool_address" "this" {
  for_each = { for backend in var.backend_addresses : backend.name => backend }

  name                    = each.key
  backend_address_pool_id = azurerm_lb_backend_address_pool.this.id
  virtual_network_id      = var.virtual_network_id
  ip_address              = each.value.ip_address

  lifecycle {
    precondition {
      condition     = var.virtual_network_id != null
      error_message = "virtual_network_id is required when backend_addresses is set."
    }
  }
}

################################################################################
# Health probe
################################################################################

resource "azurerm_lb_probe" "this" {
  name                = "${var.name}-probe"
  loadbalancer_id     = azurerm_lb.this.id
  protocol            = var.health_probe.protocol
  port                = var.health_probe.port
  request_path        = var.health_probe.protocol == "Tcp" ? null : var.health_probe.request_path
  interval_in_seconds = var.health_probe.interval_seconds
  probe_threshold     = var.health_probe.unhealthy_threshold
}

################################################################################
# Load-balancing rules
################################################################################

# One rule per port, or one HA ports rule (all protocols and ports) for an
# internal load balancer when ports is empty. Floating IP stays off, so
# backends receive traffic on their own address and need no loopback setup.
resource "azurerm_lb_rule" "this" {
  for_each = local.rules

  name                           = "${var.name}-${each.key}"
  loadbalancer_id                = azurerm_lb.this.id
  frontend_ip_configuration_name = local.frontend_name
  backend_address_pool_ids       = [azurerm_lb_backend_address_pool.this.id]
  probe_id                       = azurerm_lb_probe.this.id
  protocol                       = var.protocol
  frontend_port                  = each.value.frontend_port
  backend_port                   = each.value.backend_port
  floating_ip_enabled            = false
  load_distribution              = var.load_distribution
  idle_timeout_in_minutes        = var.idle_timeout_minutes
  tcp_reset_enabled              = var.protocol == "Udp" ? false : var.tcp_reset_enabled

  # Outbound SNAT through a public load balancer's frontend is replaced by the
  # network's NAT gateway. Internal load balancers have no outbound SNAT.
  disable_outbound_snat = var.internal_load_balancer_enabled ? null : var.outbound_snat_disabled
}
