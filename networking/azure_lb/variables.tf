################################################################################
# General
################################################################################

variable "name" {
  type        = string
  description = "Name of the load balancer and prefix for every resource created by this module."

  validation {
    condition     = can(regex("^[a-z]([a-z0-9-]{0,40}[a-z0-9])?$", var.name))
    error_message = "The name must be 1-42 characters, start with a lowercase letter, contain only lowercase letters, numbers, and hyphens, and end with a letter or number."
  }
}

variable "azure_subscription_id" {
  type        = string
  description = "ID of the Azure subscription to create the load balancer in."

  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id))
    error_message = "The azure_subscription_id must be a subscription GUID, such as 00000000-0000-0000-0000-000000000000."
  }
}

variable "location" {
  type        = string
  description = "Azure region of the load balancer and its backends."

  validation {
    condition     = can(regex("^[a-z][a-z0-9]+$", var.location))
    error_message = "The location must be an Azure region name in lowercase without spaces, such as eastus or westeurope."
  }
}

variable "resource_group_name" {
  type        = string
  description = "Name of the resource group the module creates for the load balancer. Defaults to <name>-lb."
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
# Frontend
################################################################################

variable "internal_load_balancer_enabled" {
  type        = bool
  description = "Create an internal load balancer with a private IP address from subnet_id, reachable only from the virtual network and its peers, instead of a public one."
  default     = false
}

variable "subnet_id" {
  type        = string
  description = "Subnet the internal load balancer's IP address comes from. Required when internal_load_balancer_enabled is true."
  default     = null

  validation {
    condition     = var.subnet_id == null || can(regex("(?i)/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.subnet_id))
    error_message = "The subnet_id must be a subnet resource ID ending in /providers/Microsoft.Network/virtualNetworks/<network>/subnets/<subnet>."
  }
}

variable "private_ip_address" {
  type        = string
  description = "Static private IP address of an internal load balancer, inside subnet_id. Null lets Azure pick one, which stays the same while the load balancer exists."
  default     = null

  validation {
    condition     = var.private_ip_address == null || can(cidrhost("${var.private_ip_address}/32", 0))
    error_message = "The private_ip_address must be an IPv4 address."
  }
}

variable "public_ip_id" {
  type        = string
  description = "Existing Standard static public IP address for a public load balancer, as a resource ID. Null creates one, which is deleted with the module."
  default     = null

  validation {
    condition     = var.public_ip_id == null || can(regex("(?i)/providers/Microsoft\\.Network/publicIPAddresses/[^/]+$", var.public_ip_id))
    error_message = "The public_ip_id must be a public IP address resource ID ending in /providers/Microsoft.Network/publicIPAddresses/<name>."
  }
}

variable "zones" {
  type        = list(string)
  description = "Availability zones of the frontend (the created public IP address, or the internal frontend). Empty lets Azure decide; [\"1\", \"2\", \"3\"] is zone-redundant."
  default     = []

  validation {
    condition     = alltrue([for zone in var.zones : contains(["1", "2", "3"], zone)]) && length(distinct(var.zones)) == length(var.zones)
    error_message = "The zones list can only hold 1, 2, and 3, without duplicates."
  }
}

variable "protocol" {
  type        = string
  description = "Protocol the load balancer forwards: Tcp, Udp, or All (TCP, UDP, and other IP protocols on all ports, as HA ports; internal load balancers only)."
  default     = "Tcp"

  validation {
    condition     = contains(["Tcp", "Udp", "All"], var.protocol)
    error_message = "The protocol must be Tcp, Udp, or All."
  }
}

variable "ports" {
  type = list(object({
    port         = number
    backend_port = optional(number)
  }))
  description = "Ports the load balancer accepts, each forwarded to backend_port (the same port when null). Must be empty for protocol All, and only for it."
  default     = []

  validation {
    condition     = alltrue([for port in var.ports : port.port >= 1 && port.port <= 65535 && (port.backend_port == null || try(port.backend_port >= 1 && port.backend_port <= 65535, false))])
    error_message = "Each port and backend_port must be between 1 and 65535."
  }

  validation {
    condition     = length(distinct([for port in var.ports : port.port])) == length(var.ports)
    error_message = "Each port can only be listed once."
  }

  validation {
    condition     = (var.protocol == "All") == (length(var.ports) == 0)
    error_message = "The ports list must be empty when protocol is All, and must list at least one port otherwise."
  }
}

################################################################################
# Backends
################################################################################

variable "backend_addresses" {
  type = list(object({
    name       = string
    ip_address = string
  }))
  description = "IP addresses in virtual_network_id to add to the backend pool. VM network interfaces and scale sets join the pool through the backend_address_pool_id output instead."
  default     = []

  validation {
    condition     = alltrue([for backend in var.backend_addresses : can(cidrhost("${backend.ip_address}/32", 0))]) && length(distinct([for backend in var.backend_addresses : backend.name])) == length(var.backend_addresses)
    error_message = "Each backend address needs a unique name and an IPv4 address."
  }
}

variable "virtual_network_id" {
  type        = string
  description = "Virtual network of the backend_addresses. Required when backend_addresses is set."
  default     = null

  validation {
    condition     = var.virtual_network_id == null || can(regex("(?i)/providers/Microsoft\\.Network/virtualNetworks/[^/]+$", var.virtual_network_id))
    error_message = "The virtual_network_id must be a virtual network resource ID."
  }
}

variable "load_distribution" {
  type        = string
  description = "How connections from the same client are kept on one backend: Default (5-tuple hash), SourceIP (client IP), or SourceIPProtocol (client IP and protocol)."
  default     = "Default"

  validation {
    condition     = contains(["Default", "SourceIP", "SourceIPProtocol"], var.load_distribution)
    error_message = "The load_distribution must be Default, SourceIP, or SourceIPProtocol."
  }
}

variable "idle_timeout_minutes" {
  type        = number
  description = "Minutes an idle TCP connection stays open through the load balancer."
  default     = 4

  validation {
    condition     = var.idle_timeout_minutes >= 4 && var.idle_timeout_minutes <= 100
    error_message = "The idle_timeout_minutes must be between 4 and 100."
  }
}

variable "tcp_reset_enabled" {
  type        = bool
  description = "Send TCP resets to both ends when an idle connection times out, so clients do not hang. Ignored for Udp."
  default     = true
}

variable "outbound_snat_disabled" {
  type        = bool
  description = "Stop backends of a public load balancer from using its frontend address for outbound connections. Leave on when the subnet has a NAT gateway."
  default     = true
}

variable "health_probe" {
  type = object({
    protocol            = optional(string, "Tcp")
    port                = number
    request_path        = optional(string, "/")
    interval_seconds    = optional(number, 5)
    unhealthy_threshold = optional(number, 1)
  })
  description = "Health probe for the backends. UDP cannot be probed directly, so UDP backends need a Tcp, Http, or Https probe on some port. unhealthy_threshold is the number of failed probes before a backend is taken out."

  validation {
    condition     = contains(["Tcp", "Http", "Https"], var.health_probe.protocol)
    error_message = "The health_probe protocol must be Tcp, Http, or Https."
  }

  validation {
    condition     = var.health_probe.port >= 1 && var.health_probe.port <= 65535
    error_message = "The health_probe port must be between 1 and 65535."
  }

  validation {
    condition     = var.health_probe.interval_seconds >= 5 && var.health_probe.unhealthy_threshold >= 1 && var.health_probe.unhealthy_threshold <= 100
    error_message = "The health_probe interval_seconds must be at least 5, and unhealthy_threshold between 1 and 100."
  }

  validation {
    condition     = startswith(var.health_probe.request_path, "/")
    error_message = "The health_probe request_path must start with /."
  }
}

################################################################################
# Network security
################################################################################

variable "nsg_rules_creation_enabled" {
  type        = bool
  description = "Add rules to the backends' network security group that let health probes and clients reach the backends. Passthrough keeps the client's source IP, so backends see client traffic directly."
  default     = true
}

variable "network_security_group_name" {
  type        = string
  description = "Name of the backends' subnet NSG, such as an entry of the network module's network_security_group_names output. Required when nsg_rules_creation_enabled is true."
  default     = null

  validation {
    condition     = !var.nsg_rules_creation_enabled || var.network_security_group_name != null
    error_message = "The network_security_group_name is required when nsg_rules_creation_enabled is true."
  }
}

variable "network_security_group_resource_group_name" {
  type        = string
  description = "Resource group of network_security_group_name. Required when nsg_rules_creation_enabled is true."
  default     = null

  validation {
    condition     = !var.nsg_rules_creation_enabled || var.network_security_group_resource_group_name != null
    error_message = "The network_security_group_resource_group_name is required when nsg_rules_creation_enabled is true."
  }
}

variable "nsg_rule_priority" {
  type        = number
  description = "Priority of the health probe rule; the client rule uses the next number. Both must be free in the NSG."
  default     = 1000

  validation {
    condition     = var.nsg_rule_priority >= 100 && var.nsg_rule_priority <= 4095 && floor(var.nsg_rule_priority) == var.nsg_rule_priority
    error_message = "The nsg_rule_priority must be a whole number between 100 and 4095."
  }
}

variable "ingress_source_address_prefixes" {
  type        = list(string)
  description = "IP addresses and CIDR ranges, or a single service tag, allowed to reach the backends through the load balancer. Null allows Internet for a public load balancer and VirtualNetwork for an internal one."
  default     = null

  validation {
    condition     = var.ingress_source_address_prefixes == null || try(length(var.ingress_source_address_prefixes) > 0, false)
    error_message = "The ingress_source_address_prefixes list must not be empty; use null for the default."
  }

  validation {
    condition     = try(length(var.ingress_source_address_prefixes) < 2, true) || alltrue([for prefix in coalesce(var.ingress_source_address_prefixes, []) : can(regex("^[0-9a-fA-F:.]+(/[0-9]{1,3})?$", prefix))])
    error_message = "Azure accepts a service tag such as Internet only as the single ingress_source_address_prefixes entry; a list of several may only hold IP addresses and CIDR ranges."
  }
}

variable "backend_application_security_group_ids" {
  type        = list(string)
  description = "Application security groups of the backend VMs the NSG rules apply to. Empty applies them to every address in the subnet."
  default     = []
}
