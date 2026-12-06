################################################################################
# Zone
################################################################################

output "azure_subscription_id" {
  description = "The Azure subscription ID that owns the zone."
  value       = var.azure_subscription_id
}

output "resource_group_name" {
  description = "Resource group of the zone."
  value       = local.zone_resource_group_name
}

output "zone_id" {
  description = "Resource ID of the DNS zone."
  value       = local.zone_id
}

output "zone_name" {
  description = "Name of the DNS zone, which is its domain."
  value       = local.domain
}

output "dns_name" {
  description = "Domain the zone serves, with a trailing dot."
  value       = "${local.domain}."
}

output "name_servers" {
  description = "Name servers of a public zone. Delegate to these from the registrar or parent zone (empty for a private zone)."
  value = (
    var.private_zone_enabled ? [] :
    var.zone_creation_enabled ? tolist(azurerm_dns_zone.this[0].name_servers) :
    tolist(data.azurerm_dns_zone.existing[0].name_servers)
  )
}

output "is_private_zone" {
  description = "Whether the zone is an Azure Private DNS zone."
  value       = var.private_zone_enabled
}

output "virtual_network_link_ids" {
  description = "Map of linked virtual network IDs to the IDs of their private zone links (empty for a public zone)."
  value       = { for id, link in azurerm_private_dns_zone_virtual_network_link.this : id => link.id }
}

################################################################################
# Records
################################################################################

output "record_fqdns" {
  description = "Map of record keys (\"<type> <name>\") to fully qualified record names."
  value       = local.record_fqdns

  precondition {
    condition     = alltrue([for record in values(local.records) : !record.outside_zone])
    error_message = "Every record must be inside the zone ${local.domain}: ${join(", ", [for record in values(local.records) : record.name if record.outside_zone])}."
  }

  precondition {
    condition     = length(distinct([for record in values(local.records) : "${record.type} ${record.relative_name}"])) == length(local.records)
    error_message = "More than one record of the same type resolves to the same name; list several values in one record instead."
  }

  precondition {
    condition     = !var.private_zone_enabled || alltrue([for record in values(local.records) : contains(local.private_record_types, record.type) && record.target_resource_id == null])
    error_message = "Private zones support A, AAAA, CNAME, MX, PTR, SRV, and TXT records, without target_resource_id."
  }
}
