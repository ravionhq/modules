################################################################################
# Network security groups
################################################################################

# One NSG per subnet. Azure's default rules allow traffic within the virtual
# network and from the Azure load balancer, and deny other inbound traffic.
# Workload modules add the rules they need to their subnet's NSG; the rules
# below are for traffic no module opens.
resource "azurerm_network_security_group" "this" {
  for_each = local.subnets

  name                = "${each.value.name}-nsg"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

resource "azurerm_subnet_network_security_group_association" "this" {
  for_each = local.subnets

  subnet_id                 = azurerm_subnet.this[each.key].id
  network_security_group_id = azurerm_network_security_group.this[each.key].id
}

################################################################################
# Application security groups
################################################################################

# Named groups of VM network interfaces, the Azure counterpart of GCP network
# tags. VM and scale set modules join their NICs to a group, and
# security_rules target the group by name.
resource "azurerm_application_security_group" "this" {
  for_each = toset(var.application_security_groups)

  name                = "${var.name}-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

################################################################################
# Security rules
################################################################################

resource "azurerm_network_security_rule" "this" {
  for_each = local.security_rules

  name                        = each.value.key
  description                 = coalesce(each.value.rule.description, "Managed by Terraform (networking/azure_vnet).")
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.this[each.value.tier].name
  direction                   = each.value.rule.direction
  access                      = each.value.rule.access
  priority                    = each.value.rule.priority
  protocol                    = each.value.rule.protocol

  source_port_range       = "*"
  destination_port_range  = length(each.value.rule.ports) == 0 ? "*" : null
  destination_port_ranges = length(each.value.rule.ports) > 0 ? each.value.rule.ports : null

  # Service tags such as Internet are only valid as a single prefix.
  source_address_prefix   = length(each.value.rule.source_application_security_groups) == 0 && length(each.value.rule.source_address_prefixes) <= 1 ? try(each.value.rule.source_address_prefixes[0], "*") : null
  source_address_prefixes = length(each.value.rule.source_address_prefixes) > 1 ? each.value.rule.source_address_prefixes : null
  source_application_security_group_ids = (
    length(each.value.rule.source_application_security_groups) > 0
    ? [for group in each.value.rule.source_application_security_groups : azurerm_application_security_group.this[group].id]
    : null
  )

  # Service tags such as Internet are only valid as a single prefix.
  destination_address_prefix   = length(each.value.rule.destination_application_security_groups) == 0 && length(each.value.rule.destination_address_prefixes) <= 1 ? try(each.value.rule.destination_address_prefixes[0], "*") : null
  destination_address_prefixes = length(each.value.rule.destination_address_prefixes) > 1 ? each.value.rule.destination_address_prefixes : null
  destination_application_security_group_ids = (
    length(each.value.rule.destination_application_security_groups) > 0
    ? [for group in each.value.rule.destination_application_security_groups : azurerm_application_security_group.this[group].id]
    : null
  )

  lifecycle {
    precondition {
      condition = alltrue([
        for group in concat(each.value.rule.source_application_security_groups, each.value.rule.destination_application_security_groups) :
        contains(var.application_security_groups, group)
      ])
      error_message = "Security rule ${each.value.key} references an application security group that is not in application_security_groups."
    }
  }
}
