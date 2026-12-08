################################################################################
# General
################################################################################

variable "azure_subscription_id" {
  type        = string
  description = "ID of the Azure subscription that owns the DNS zone."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id))
    error_message = "The azure_subscription_id must be a subscription GUID, such as 00000000-0000-0000-0000-000000000000."
  }
}

variable "location" {
  type        = string
  description = "Azure region of the resource group the module creates. DNS zones are global."

  validation {
    condition     = can(regex("^[a-z][a-z0-9]+$", var.location))
    error_message = "The location must be an Azure region name in lowercase without spaces, such as eastus or westeurope."
  }
}

variable "resource_group_name" {
  type        = string
  description = "Name of the resource group the module creates for a new zone. Defaults to the domain with dots replaced by hyphens, plus -dns."
  default     = null

  validation {
    condition     = var.resource_group_name == null || can(regex("^[-\\w\\._\\(\\)]{1,89}[-\\w_\\(\\)]$", var.resource_group_name))
    error_message = "The resource_group_name must be 1-90 letters, numbers, underscores, hyphens, periods, and parentheses, and must not end with a period."
  }
}

variable "tags" {
  type        = map(string)
  description = "A map of tags to assign to the zone, its records, and its resource group."
  default     = {}
}

################################################################################
# DNS zone
################################################################################

variable "zone_creation_enabled" {
  type        = bool
  description = "Create a new DNS zone. Set to false to manage records in an existing zone named dns_name in zone_resource_group_name."
  default     = true
}

variable "dns_name" {
  type        = string
  description = "Domain the zone serves, such as example.com. Azure DNS zones are named after their domain, so this also names an existing zone."

  validation {
    condition     = can(regex("^([a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?\\.)*[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?\\.?$", var.dns_name))
    error_message = "The dns_name must be a valid domain name, such as example.com."
  }
}

variable "zone_resource_group_name" {
  type        = string
  description = "Resource group of the existing zone. Required when zone_creation_enabled is false."
  default     = null
}

variable "private_zone_enabled" {
  type        = bool
  description = "Use an Azure Private DNS zone, resolvable only from linked virtual networks, instead of a public zone."
  default     = false
}

variable "private_zone_virtual_network_ids" {
  type        = list(string)
  description = "Virtual networks the created private zone is linked to, as resource IDs (/subscriptions/<id>/resourceGroups/<group>/providers/Microsoft.Network/virtualNetworks/<name>). Each link is keyed by its network ID, so the IDs must be known when planning."
  default     = []

  validation {
    condition     = alltrue([for id in var.private_zone_virtual_network_ids : can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+$", id))])
    error_message = "Each private_zone_virtual_network_ids entry must be a virtual network resource ID."
  }
}

variable "private_zone_registration_enabled" {
  type        = bool
  description = "Register the VMs of the linked virtual networks in the private zone automatically. A virtual network can have auto-registration in only one private zone."
  default     = false
}

################################################################################
# Records
################################################################################

variable "records" {
  type = list(object({
    name               = string
    type               = string
    ttl                = optional(number, 300)
    values             = optional(list(string), [])
    target_resource_id = optional(string)
  }))
  description = <<-EOT
    DNS record sets to create in the zone. name is "@" for the zone apex, a
    name relative to the zone (app), or a fully qualified name (app.example.com
    or app.example.com.). values use zone file syntax: an address for A and
    AAAA, a host name for CNAME, NS, and PTR, "10 mx.example.com." for MX,
    "10 5 443 host.example.com." for SRV (priority weight port target),
    "0 issue \"letsencrypt.org\"" for CAA, and the text for TXT.
    Public A, AAAA, and CNAME records can set target_resource_id instead of
    values to alias an Azure resource (a public IP address, Front Door, or
    Traffic Manager profile), so the record follows its address.
  EOT
  default     = []

  validation {
    condition     = alltrue([for record in var.records : contains(["A", "AAAA", "CAA", "CNAME", "MX", "NS", "PTR", "SRV", "TXT"], record.type)])
    error_message = "Each record type must be one Azure DNS supports: A, AAAA, CAA, CNAME, MX, NS, PTR, SRV, or TXT."
  }

  validation {
    condition     = alltrue([for record in var.records : record.ttl >= 0 && record.ttl <= 2147483647])
    error_message = "Each record ttl must be 0 or greater."
  }

  validation {
    condition = alltrue([
      for record in var.records :
      record.target_resource_id == null ? length(record.values) > 0 : length(record.values) == 0 && contains(["A", "AAAA", "CNAME"], record.type)
    ])
    error_message = "Each record needs values, or (A, AAAA, and CNAME only) a target_resource_id and no values."
  }

  validation {
    condition     = alltrue([for record in var.records : record.type != "CNAME" || length(record.values) <= 1])
    error_message = "A CNAME record takes one value."
  }

  validation {
    condition = alltrue([
      for record in var.records : alltrue([
        for value in record.values : (
          record.type == "A" ? can(cidrhost("${value}/32", 0)) :
          record.type == "AAAA" ? can(cidrhost("${value}/128", 0)) :
          record.type == "MX" ? can(regex("^[0-9]+\\s+\\S+$", value)) :
          record.type == "SRV" ? can(regex("^[0-9]+\\s+[0-9]+\\s+[0-9]+\\s+\\S+$", value)) :
          record.type == "CAA" ? can(regex("^[0-9]+\\s+[a-zA-Z0-9]+\\s+\"?[^\"]*\"?$", value)) :
          length(value) > 0
        )
      ])
    ])
    error_message = "Each record value must match its type: an IPv4 address for A, an IPv6 address for AAAA, \"<preference> <host>\" for MX, \"<priority> <weight> <port> <target>\" for SRV, and \"<flags> <tag> <value>\" for CAA."
  }

  validation {
    condition     = length(distinct([for record in var.records : "${record.name}|${record.type}"])) == length(var.records)
    error_message = "Each record name and type pair can only appear once; list several values in one record instead."
  }
}
