################################################################################
# Data Sources
################################################################################

# Object ID of the identity running Terraform, granted AcrPush so builds that
# run as the same runner identity can push, and its client ID, which the
# release teardown requests tokens for.
data "azurerm_client_config" "current" {}

# Address ranges of the subnet an internal load balancer's frontend is placed
# in, to check that a static private IP belongs to it.
data "azurerm_subnet" "load_balancer" {
  count = var.load_balancer_scheme == "internal" && var.load_balancer_subnet_id != null ? 1 : 0

  name                 = local.load_balancer_subnet_parts[2]
  virtual_network_name = local.load_balancer_subnet_parts[1]
  resource_group_name  = local.load_balancer_subnet_parts[0]
}
