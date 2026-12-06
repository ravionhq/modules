locals {
  ################################################################################
  # Tags
  ################################################################################

  default_tags = {
    ManagedBy = "terraform"
    Module    = "networking/azure_vnet"
  }
  tags = merge(local.default_tags, var.tags)

  resource_group_name = coalesce(var.resource_group_name, "${var.name}-network")

  ################################################################################
  # Address plan
  ################################################################################

  # vnet_cidr is split into 16 blocks. The private subnet takes the first
  # quarter (blocks 0-3) because AKS nodes and VMs live there; public, database,
  # and private endpoint subnets take one block each; blocks 7-15 stay free for
  # later subnets (Application Gateway, Bastion, VPN gateway). With a /16:
  #   private /18, public /20, database /20, private endpoints /20
  subnet_cidrs = {
    private             = cidrsubnet(var.vnet_cidr, 2, 0)
    public              = cidrsubnet(var.vnet_cidr, 4, 4)
    database            = cidrsubnet(var.vnet_cidr, 4, 5)
    "private-endpoints" = cidrsubnet(var.vnet_cidr, 4, 6)
  }

  database_delegations = {
    postgresql = "Microsoft.DBforPostgreSQL/flexibleServers"
    mysql      = "Microsoft.DBforMySQL/flexibleServers"
    none       = null
  }

  subnet_tiers = concat(
    ["private"],
    var.public_subnet_enabled ? ["public"] : [],
    var.database_subnet_enabled ? ["database"] : [],
    var.private_endpoints_enabled ? ["private-endpoints"] : [],
  )

  subnets = {
    for tier in local.subnet_tiers : tier => {
      name              = "${var.name}-${tier}"
      cidr              = local.subnet_cidrs[tier]
      service_endpoints = contains(["public", "private"], tier) ? var.subnet_service_endpoints : []
      delegation        = tier == "database" ? local.database_delegations[var.database_subnet_delegation] : null
    }
  }

  ################################################################################
  # NAT gateway
  ################################################################################

  nat_public_ip_ids = (
    !var.nat_enabled ? [] :
    length(var.nat_public_ip_ids) > 0 ? var.nat_public_ip_ids :
    azurerm_public_ip.nat[*].id
  )

  ################################################################################
  # Security rules
  ################################################################################

  # One NSG rule per security_rules entry and subnet it applies to. Subnets
  # that are turned off are skipped.
  security_rules = {
    for item in flatten([
      for key, rule in var.security_rules : [
        for tier in rule.subnets : {
          key  = key
          tier = tier
          rule = rule
        } if contains(local.subnet_tiers, tier)
      ]
    ]) : "${item.tier}/${item.key}" => item
  }

  ################################################################################
  # Private endpoints
  ################################################################################

  private_dns_zones = var.private_endpoints_enabled ? toset(var.private_dns_zones) : toset([])

  ################################################################################
  # Flow logs
  ################################################################################

  flow_logs_storage_account_name = "flowlogs${substr(sha1("${var.azure_subscription_id}/${local.resource_group_name}/${var.name}"), 0, 16)}"
  flow_logs_storage_account_id = (
    !var.flow_logs_enabled ? null :
    var.flow_logs_storage_account_id != null ? var.flow_logs_storage_account_id :
    azurerm_storage_account.flow_logs[0].id
  )
}
