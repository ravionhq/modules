################################################################################
# Record sets
################################################################################

# Azure DNS has one resource type per record type. Each record lands in the
# resource matching its type and the zone's visibility. Values use zone file
# syntax and are split into the fields Azure expects.

################################################################################
# Public zone records
################################################################################

resource "azurerm_dns_a_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "A" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  records             = each.value.target_resource_id == null ? each.value.values : null
  target_resource_id  = each.value.target_resource_id
  tags                = local.tags
}

resource "azurerm_dns_aaaa_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "AAAA" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  records             = each.value.target_resource_id == null ? each.value.values : null
  target_resource_id  = each.value.target_resource_id
  tags                = local.tags
}

resource "azurerm_dns_caa_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "CAA" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl

  dynamic "record" {
    for_each = each.value.values

    content {
      flags = tonumber(regex("^([0-9]+)\\s+([a-zA-Z0-9]+)\\s+\"?([^\"]*)\"?$", record.value)[0])
      tag   = regex("^([0-9]+)\\s+([a-zA-Z0-9]+)\\s+\"?([^\"]*)\"?$", record.value)[1]
      value = regex("^([0-9]+)\\s+([a-zA-Z0-9]+)\\s+\"?([^\"]*)\"?$", record.value)[2]
    }
  }

  tags = local.tags
}

resource "azurerm_dns_cname_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "CNAME" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  record              = each.value.target_resource_id == null ? one(each.value.values) : null
  target_resource_id  = each.value.target_resource_id
  tags                = local.tags
}

resource "azurerm_dns_mx_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "MX" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl

  dynamic "record" {
    for_each = each.value.values

    content {
      preference = tonumber(regex("^([0-9]+)\\s+(\\S+)$", record.value)[0])
      exchange   = regex("^([0-9]+)\\s+(\\S+)$", record.value)[1]
    }
  }

  tags = local.tags
}

resource "azurerm_dns_ns_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "NS" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  records             = each.value.values
  tags                = local.tags
}

resource "azurerm_dns_ptr_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "PTR" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  records             = each.value.values
  tags                = local.tags
}

resource "azurerm_dns_srv_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "SRV" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl

  dynamic "record" {
    for_each = each.value.values

    content {
      priority = tonumber(regex("^([0-9]+)\\s+([0-9]+)\\s+([0-9]+)\\s+(\\S+)$", record.value)[0])
      weight   = tonumber(regex("^([0-9]+)\\s+([0-9]+)\\s+([0-9]+)\\s+(\\S+)$", record.value)[1])
      port     = tonumber(regex("^([0-9]+)\\s+([0-9]+)\\s+([0-9]+)\\s+(\\S+)$", record.value)[2])
      target   = regex("^([0-9]+)\\s+([0-9]+)\\s+([0-9]+)\\s+(\\S+)$", record.value)[3]
    }
  }

  tags = local.tags
}

resource "azurerm_dns_txt_record" "this" {
  for_each = { for key, record in local.public_records : key => record if record.type == "TXT" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl

  dynamic "record" {
    for_each = each.value.values

    content {
      # Zone file syntax quotes TXT strings; Azure stores them unquoted.
      value = can(regex("^\".*\"$", record.value)) ? substr(record.value, 1, length(record.value) - 2) : record.value
    }
  }

  tags = local.tags
}

################################################################################
# Private zone records
################################################################################

resource "azurerm_private_dns_a_record" "this" {
  for_each = { for key, record in local.private_records : key => record if record.type == "A" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  records             = each.value.values
  tags                = local.tags
}

resource "azurerm_private_dns_aaaa_record" "this" {
  for_each = { for key, record in local.private_records : key => record if record.type == "AAAA" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  records             = each.value.values
  tags                = local.tags
}

resource "azurerm_private_dns_cname_record" "this" {
  for_each = { for key, record in local.private_records : key => record if record.type == "CNAME" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  record              = one(each.value.values)
  tags                = local.tags
}

resource "azurerm_private_dns_mx_record" "this" {
  for_each = { for key, record in local.private_records : key => record if record.type == "MX" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl

  dynamic "record" {
    for_each = each.value.values

    content {
      preference = tonumber(regex("^([0-9]+)\\s+(\\S+)$", record.value)[0])
      exchange   = regex("^([0-9]+)\\s+(\\S+)$", record.value)[1]
    }
  }

  tags = local.tags
}

resource "azurerm_private_dns_ptr_record" "this" {
  for_each = { for key, record in local.private_records : key => record if record.type == "PTR" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl
  records             = each.value.values
  tags                = local.tags
}

resource "azurerm_private_dns_srv_record" "this" {
  for_each = { for key, record in local.private_records : key => record if record.type == "SRV" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl

  dynamic "record" {
    for_each = each.value.values

    content {
      priority = tonumber(regex("^([0-9]+)\\s+([0-9]+)\\s+([0-9]+)\\s+(\\S+)$", record.value)[0])
      weight   = tonumber(regex("^([0-9]+)\\s+([0-9]+)\\s+([0-9]+)\\s+(\\S+)$", record.value)[1])
      port     = tonumber(regex("^([0-9]+)\\s+([0-9]+)\\s+([0-9]+)\\s+(\\S+)$", record.value)[2])
      target   = regex("^([0-9]+)\\s+([0-9]+)\\s+([0-9]+)\\s+(\\S+)$", record.value)[3]
    }
  }

  tags = local.tags
}

resource "azurerm_private_dns_txt_record" "this" {
  for_each = { for key, record in local.private_records : key => record if record.type == "TXT" }

  name                = each.value.relative_name
  zone_name           = local.zone_name
  resource_group_name = local.zone_resource_group_name
  ttl                 = each.value.ttl

  dynamic "record" {
    for_each = each.value.values

    content {
      # Zone file syntax quotes TXT strings; Azure stores them unquoted.
      value = can(regex("^\".*\"$", record.value)) ? substr(record.value, 1, length(record.value) - 2) : record.value
    }
  }

  tags = local.tags
}
