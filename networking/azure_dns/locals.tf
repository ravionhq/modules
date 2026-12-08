locals {
  default_tags = {
    ManagedBy = "terraform"
    Module    = "networking/azure_dns"
  }
  tags = merge(local.default_tags, var.tags)

  # Azure zone names are the domain itself, without a trailing dot.
  domain = lower(trimsuffix(var.dns_name, "."))

  create_public_zone  = var.zone_creation_enabled && !var.private_zone_enabled
  create_private_zone = var.zone_creation_enabled && var.private_zone_enabled

  zone_resource_group_name = var.zone_creation_enabled ? azurerm_resource_group.this[0].name : var.zone_resource_group_name

  zone_id = (
    local.create_public_zone ? azurerm_dns_zone.this[0].id :
    local.create_private_zone ? azurerm_private_dns_zone.this[0].id :
    var.private_zone_enabled ? data.azurerm_private_dns_zone.existing[0].id :
    data.azurerm_dns_zone.existing[0].id
  )

  # The zone's name, which records reference. Taken from the zone so records
  # wait for a created zone.
  zone_name = (
    local.create_public_zone ? azurerm_dns_zone.this[0].name :
    local.create_private_zone ? azurerm_private_dns_zone.this[0].name :
    local.domain
  )

  # Azure record names are relative to the zone: "@" is the apex. A name equal
  # to the domain or ending in it is shortened, a name ending in a dot is
  # fully qualified, and any other name is already relative (app).
  records = {
    for record in var.records : "${record.type} ${record.name}" => merge(record, {
      relative_name = (
        record.name == "@" || lower(trimsuffix(record.name, ".")) == local.domain ? "@" :
        endswith(lower(trimsuffix(record.name, ".")), ".${local.domain}") ? trimsuffix(lower(trimsuffix(record.name, ".")), ".${local.domain}") :
        lower(trimsuffix(record.name, "."))
      )
      outside_zone = (
        endswith(record.name, ".") &&
        lower(trimsuffix(record.name, ".")) != local.domain &&
        !endswith(lower(trimsuffix(record.name, ".")), ".${local.domain}")
      )
      # Zone file syntax quotes TXT strings and splits long ones into chunks
      # ("part1" "part2"); Azure takes the joined, unquoted text and splits it
      # itself.
      txt_values = [
        for value in record.values : (
          can(regex("^\\s*\"(?:[^\"\\\\]|\\\\.)*\"(?:\\s+\"(?:[^\"\\\\]|\\\\.)*\")*\\s*$", value))
          ? replace(replace(join("", [for chunk in regexall("\"((?:[^\"\\\\]|\\\\.)*)\"", value) : chunk[0]]), "\\\"", "\""), "\\\\", "\\")
          : value
        )
      ]
    })
  }

  record_fqdns = {
    for key, record in local.records : key => record.relative_name == "@" ? "${local.domain}." : "${record.relative_name}.${local.domain}."
  }

  public_records  = var.private_zone_enabled ? {} : local.records
  private_records = var.private_zone_enabled ? local.records : {}

  private_record_types = ["A", "AAAA", "CNAME", "MX", "PTR", "SRV", "TXT"]
}
