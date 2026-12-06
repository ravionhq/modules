locals {
  default_tags = {
    ManagedBy = "terraform"
    Module    = "networking/azure_lb"
  }
  tags = merge(local.default_tags, var.tags)

  frontend_name = "${var.name}-frontend"

  public_ip_creation_enabled = !var.internal_load_balancer_enabled && var.public_ip_id == null
  public_ip_id               = local.public_ip_creation_enabled ? azurerm_public_ip.this[0].id : var.public_ip_id

  # Empty ports is one HA ports rule: frontend and backend port 0, protocol All.
  rules = length(var.ports) == 0 ? {
    ha-ports = { frontend_port = 0, backend_port = 0 }
    } : {
    for port in var.ports : tostring(port.port) => {
      frontend_port = port.port
      backend_port  = coalesce(port.backend_port, port.port)
    }
  }

  ingress_source_address_prefixes = (
    var.ingress_source_address_prefixes != null ? var.ingress_source_address_prefixes :
    [var.internal_load_balancer_enabled ? "VirtualNetwork" : "Internet"]
  )
}
