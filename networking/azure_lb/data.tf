# An existing public IP address, looked up for the ip_address output.
data "azurerm_public_ip" "existing" {
  count = !var.internal_load_balancer_enabled && var.public_ip_id != null ? 1 : 0

  name                = reverse(split("/", var.public_ip_id))[0]
  resource_group_name = split("/", var.public_ip_id)[4]
}
