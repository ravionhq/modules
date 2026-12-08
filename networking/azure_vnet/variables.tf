################################################################################
# General
################################################################################

variable "name" {
  type        = string
  description = "Name prefix for all resources created by this module. Also the virtual network name."

  validation {
    condition     = can(regex("^[a-z]([a-z0-9-]{0,28}[a-z0-9])?$", var.name))
    error_message = "The name must be 1-30 characters, start with a lowercase letter, contain only lowercase letters, numbers, and hyphens, and end with a letter or number."
  }
}

variable "azure_subscription_id" {
  type        = string
  description = "ID of the Azure subscription to create the network in."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id))
    error_message = "The azure_subscription_id must be a subscription GUID, such as 00000000-0000-0000-0000-000000000000."
  }
}

variable "location" {
  type        = string
  description = "Azure region of the network, such as eastus or westeurope. A virtual network is regional; create another network and peer it for another region."

  validation {
    condition     = can(regex("^[a-z][a-z0-9]+$", var.location))
    error_message = "The location must be an Azure region name in lowercase without spaces, such as eastus or westeurope."
  }
}

variable "resource_group_name" {
  type        = string
  description = "Name of the resource group the module creates for every resource of the network. Defaults to <name>-network."
  default     = null

  validation {
    condition     = var.resource_group_name == null || can(regex("^[-\\w\\._\\(\\)]{1,89}[-\\w_\\(\\)]$", var.resource_group_name))
    error_message = "The resource_group_name must be 1-90 letters, numbers, underscores, hyphens, periods, and parentheses, and must not end with a period."
  }
}

variable "tags" {
  type        = map(string)
  description = "A map of tags to assign to resources."
  default     = {}
}

################################################################################
# Network
################################################################################

variable "vnet_cidr" {
  type        = string
  description = <<-EOT
    IPv4 address space of the virtual network, split into 16 blocks. The
    private subnet takes the first quarter and the public, database, and
    private endpoint subnets one block each; the rest stays free. With the
    default 10.0.0.0/16: private 10.0.0.0/18, public 10.0.64.0/20, database
    10.0.80.0/20, private endpoints 10.0.96.0/20.
  EOT
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vnet_cidr, 0)) && try(tonumber(split("/", var.vnet_cidr)[1]) >= 8 && tonumber(split("/", var.vnet_cidr)[1]) <= 24, false)
    error_message = "The vnet_cidr must be a valid IPv4 CIDR block with a prefix length between /8 and /24."
  }
}

################################################################################
# Subnets
################################################################################

variable "public_subnet_enabled" {
  type        = bool
  description = "Create the public subnet, for VMs and load balancer backends with public IP addresses."
  default     = true
}

variable "database_subnet_enabled" {
  type        = bool
  description = "Create the database subnet, delegated to Azure Database flexible servers with private access."
  default     = true
}

variable "database_subnet_delegation" {
  type        = string
  description = "Service the database subnet is delegated to: postgresql (Azure Database for PostgreSQL flexible server), mysql (Azure Database for MySQL flexible server), or none. A subnet can be delegated to only one service."
  default     = "postgresql"

  validation {
    condition     = contains(["postgresql", "mysql", "none"], var.database_subnet_delegation)
    error_message = "The database_subnet_delegation must be postgresql, mysql, or none."
  }
}

variable "subnet_service_endpoints" {
  type        = list(string)
  description = "Service endpoints on the public and private subnets, so their traffic to these Azure services stays on the Azure backbone and service firewalls can allow the subnet."
  default     = ["Microsoft.Storage", "Microsoft.KeyVault"]

  validation {
    condition     = alltrue([for endpoint in var.subnet_service_endpoints : can(regex("^Microsoft\\.[A-Za-z.]+$", endpoint))])
    error_message = "Each service endpoint must be an Azure service endpoint name, such as Microsoft.Storage."
  }
}

################################################################################
# NAT gateway
################################################################################

variable "nat_enabled" {
  type        = bool
  description = "Create a NAT gateway on the public and private subnets, so VMs and AKS nodes without public IP addresses can reach the internet. Subnets have no default outbound access."
  default     = true
}

variable "nat_public_ip_count" {
  type        = number
  description = "Number of static public IP addresses the module creates for the NAT gateway. Each address adds 64,512 SNAT ports. Ignored when nat_public_ip_ids is set."
  default     = 1

  validation {
    condition     = var.nat_public_ip_count >= 0 && var.nat_public_ip_count <= 16 && floor(var.nat_public_ip_count) == var.nat_public_ip_count
    error_message = "The nat_public_ip_count must be a whole number between 0 and 16."
  }
}

variable "nat_public_ip_ids" {
  type        = list(string)
  description = "Existing Standard static public IP addresses for the NAT gateway, as resource IDs. Use this to keep NAT IP addresses stable when the network is recreated."
  default     = []

  validation {
    condition     = length(var.nat_public_ip_ids) <= 16 && alltrue([for id in var.nat_public_ip_ids : can(regex("(?i)/providers/Microsoft\\.Network/publicIPAddresses/[^/]+$", id))])
    error_message = "Each nat_public_ip_ids entry must be a public IP address resource ID ending in /providers/Microsoft.Network/publicIPAddresses/<name>, at most 16."
  }
}

variable "nat_idle_timeout_minutes" {
  type        = number
  description = "Minutes an idle TCP connection keeps its NAT port."
  default     = 4

  validation {
    condition     = var.nat_idle_timeout_minutes >= 4 && var.nat_idle_timeout_minutes <= 120
    error_message = "The nat_idle_timeout_minutes must be between 4 and 120."
  }
}

variable "nat_zones" {
  type        = list(string)
  description = "Availability zone of the NAT gateway and its public IP addresses, as a one-item list such as [\"1\"]. Empty lets Azure place them."
  default     = []

  validation {
    condition     = length(var.nat_zones) <= 1 && alltrue([for zone in var.nat_zones : contains(["1", "2", "3"], zone)])
    error_message = "The nat_zones list can hold at most one zone: 1, 2, or 3."
  }
}

################################################################################
# Private endpoints
################################################################################

variable "private_endpoints_enabled" {
  type        = bool
  description = "Create a subnet for private endpoints and the private DNS zones in private_dns_zones, linked to this network, so PaaS services get private IP addresses here."
  default     = true
}

variable "private_dns_zones" {
  type        = list(string)
  description = "Private Link DNS zones to create and link to the network. Private endpoints register their addresses in the zone of their service."
  default = [
    "privatelink.blob.core.windows.net",
    "privatelink.vaultcore.azure.net",
    "privatelink.azurecr.io",
    "privatelink.redis.cache.windows.net",
    "privatelink.postgres.database.azure.com",
  ]

  validation {
    condition     = alltrue([for zone in var.private_dns_zones : can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", zone))])
    error_message = "Each private_dns_zones entry must be a lowercase domain name, such as privatelink.blob.core.windows.net."
  }
}

################################################################################
# Flow logs
################################################################################

variable "flow_logs_enabled" {
  type        = bool
  description = "Record virtual network flow logs through Network Watcher. Needs Network Watcher in the region, which Azure enables by default."
  default     = false
}

variable "flow_logs_storage_account_id" {
  type        = string
  description = "Existing storage account for flow logs, in the same region. Null creates one in the network's resource group."
  default     = null
}

variable "flow_logs_retention_days" {
  type        = number
  description = "Days to keep flow logs in the storage account. 0 keeps them forever."
  default     = 90

  validation {
    condition     = var.flow_logs_retention_days >= 0 && var.flow_logs_retention_days <= 365 && floor(var.flow_logs_retention_days) == var.flow_logs_retention_days
    error_message = "The flow_logs_retention_days must be a whole number between 0 and 365."
  }
}

variable "network_watcher_name" {
  type        = string
  description = "Network Watcher of the region. Defaults to NetworkWatcher_<location>, the name Azure gives it."
  default     = null
}

variable "network_watcher_resource_group_name" {
  type        = string
  description = "Resource group of the Network Watcher."
  default     = "NetworkWatcherRG"
}

################################################################################
# Network security
################################################################################

variable "application_security_groups" {
  type        = list(string)
  description = "Application security groups to create, by short name (the group is named <name>-<short name>). VM modules join their network interfaces to a group, and security_rules target it, like GCP network tags."
  default     = []

  validation {
    condition     = length(distinct(var.application_security_groups)) == length(var.application_security_groups) && alltrue([for group in var.application_security_groups : can(regex("^[a-z]([a-z0-9-]{0,48}[a-z0-9])?$", group))])
    error_message = "Each application security group name must be unique, 1-50 characters, start with a lowercase letter, contain only lowercase letters, numbers, and hyphens, and end with a letter or number."
  }
}

variable "security_rules" {
  type = map(object({
    description                             = optional(string)
    subnets                                 = optional(list(string), ["public", "private"])
    direction                               = optional(string, "Inbound")
    access                                  = optional(string, "Allow")
    priority                                = number
    protocol                                = optional(string, "Tcp")
    ports                                   = optional(list(string), [])
    source_address_prefixes                 = optional(list(string), [])
    source_application_security_groups      = optional(list(string), [])
    destination_address_prefixes            = optional(list(string), [])
    destination_application_security_groups = optional(list(string), [])
  }))
  description = <<-EOT
    Extra NSG rules, keyed by a short name that becomes the rule name. Each
    rule is added to the NSG of every subnet in subnets (public, private,
    database, private-endpoints) and allows or denies one protocol on the
    listed destination ports (all ports when empty). Sources and destinations
    are IP addresses and CIDR ranges, a single service tag (such as Internet
    or VirtualNetwork), or application_security_groups by short name; an empty side matches any
    address. Azure already allows traffic within the virtual network and from
    the Azure load balancer.
  EOT
  default     = {}

  validation {
    condition     = alltrue([for key, rule in var.security_rules : can(regex("^[a-z]([a-z0-9-]{0,62}[a-z0-9])?$", key))])
    error_message = "Each security_rules key must be 1-64 characters, start with a lowercase letter, contain only lowercase letters, numbers, and hyphens, and end with a letter or number."
  }

  validation {
    condition     = alltrue([for rule in values(var.security_rules) : contains(["Inbound", "Outbound"], rule.direction) && contains(["Allow", "Deny"], rule.access)])
    error_message = "Each security rule direction must be Inbound or Outbound, and its access must be Allow or Deny."
  }

  validation {
    condition     = alltrue([for rule in values(var.security_rules) : contains(["Tcp", "Udp", "Icmp", "Esp", "Ah", "*"], rule.protocol)])
    error_message = "Each security rule protocol must be one of Tcp, Udp, Icmp, Esp, Ah, or * (all)."
  }

  validation {
    condition     = alltrue([for rule in values(var.security_rules) : length(rule.ports) == 0 || contains(["Tcp", "Udp"], rule.protocol)])
    error_message = "Security rule ports can only be set for the Tcp and Udp protocols."
  }

  validation {
    condition     = alltrue([for rule in values(var.security_rules) : alltrue([for port in rule.ports : can(regex("^[0-9]{1,5}(-[0-9]{1,5})?$", port))])])
    error_message = "Each security rule port must be a port or range, such as 443 or 8000-8100."
  }

  validation {
    condition     = alltrue([for rule in values(var.security_rules) : rule.priority >= 100 && rule.priority <= 4096 && floor(rule.priority) == rule.priority])
    error_message = "Each security rule priority must be a whole number between 100 and 4096."
  }

  validation {
    condition = length(distinct([
      for rule in values(var.security_rules) : "${rule.direction}/${rule.priority}"
    ])) == length(var.security_rules)
    error_message = "Each security rule needs a priority no other rule of the same direction uses."
  }

  validation {
    condition = alltrue([
      for rule in values(var.security_rules) :
      length(rule.subnets) > 0 && alltrue([for tier in rule.subnets : contains(["public", "private", "database", "private-endpoints"], tier)])
    ])
    error_message = "Each security rule needs subnets from public, private, database, and private-endpoints."
  }

  validation {
    condition = alltrue([
      for rule in values(var.security_rules) :
      rule.direction == "Inbound"
      ? length(rule.source_address_prefixes) + length(rule.source_application_security_groups) > 0
      : length(rule.destination_address_prefixes) + length(rule.destination_application_security_groups) > 0
    ])
    error_message = "An Inbound security rule needs source_address_prefixes or source_application_security_groups. An Outbound rule needs destination_address_prefixes or destination_application_security_groups."
  }

  validation {
    condition = alltrue([
      for rule in values(var.security_rules) :
      (length(rule.source_address_prefixes) == 0 || length(rule.source_application_security_groups) == 0) &&
      (length(rule.destination_address_prefixes) == 0 || length(rule.destination_application_security_groups) == 0)
    ])
    error_message = "A security rule side can use address prefixes or application security groups, not both."
  }

  validation {
    condition = alltrue(flatten([
      for rule in values(var.security_rules) : [
        for prefixes in [rule.source_address_prefixes, rule.destination_address_prefixes] :
        length(prefixes) < 2 || alltrue([for prefix in prefixes : can(regex("^[0-9a-fA-F:.]+(/[0-9]{1,3})?$", prefix))])
      ]
    ]))
    error_message = "Azure accepts a service tag such as Internet only as the single address prefix of a rule side; a list of several may only hold IP addresses and CIDR ranges."
  }
}

################################################################################
# Virtual network peering
################################################################################

variable "vnet_peerings" {
  type = map(object({
    remote_virtual_network_id = string
    allow_forwarded_traffic   = optional(bool, false)
    allow_gateway_transit     = optional(bool, false)
    use_remote_gateways       = optional(bool, false)
  }))
  description = <<-EOT
    Virtual network peerings from this network, keyed by a short name.
    remote_virtual_network_id is the peer network's resource ID. Traffic flows
    only once the peer network creates the matching peering back to this
    network; this module cannot manage the peer side.
  EOT
  default     = {}

  validation {
    condition     = alltrue([for key, peering in var.vnet_peerings : can(regex("^[a-z]([a-z0-9-]{0,48}[a-z0-9])?$", key))])
    error_message = "Each vnet_peerings key must be 1-50 characters, start with a lowercase letter, contain only lowercase letters, numbers, and hyphens, and end with a letter or number."
  }

  validation {
    condition     = alltrue([for peering in values(var.vnet_peerings) : can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+$", peering.remote_virtual_network_id))])
    error_message = "Each remote_virtual_network_id must be a virtual network resource ID (/subscriptions/<id>/resourceGroups/<group>/providers/Microsoft.Network/virtualNetworks/<name>)."
  }

  validation {
    condition     = alltrue([for peering in values(var.vnet_peerings) : !(peering.allow_gateway_transit && peering.use_remote_gateways)])
    error_message = "A peering cannot both allow gateway transit and use remote gateways."
  }
}
