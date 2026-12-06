# Azure DNS module tests — run from module root: tofu test

# Azure resource IDs are validated by the provider, so mocks return real-shaped IDs.
mock_provider "azurerm" {
  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/example-com-dns"
    }
  }

  mock_resource "azurerm_dns_zone" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/example-com-dns/providers/Microsoft.Network/dnsZones/example.com"
      name_servers = ["ns1-01.azure-dns.com.", "ns2-01.azure-dns.net."]
    }
  }

  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/internal-example-com-dns/providers/Microsoft.Network/privateDnsZones/internal.example.com"
    }
  }

  mock_data "azurerm_dns_zone" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/dns/providers/Microsoft.Network/dnsZones/existing.example.com"
      name_servers = ["ns1-02.azure-dns.com."]
    }
  }
}

variables {
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus"
}

run "public_zone_with_records" {
  command = plan

  variables {
    dns_name = "Example.com."
    records = [
      { name = "@", type = "TXT", values = ["\"v=spf1 -all\""] },
      { name = "sel._domainkey", type = "TXT", values = ["\"v=DKIM1; k=rsa; p=MIIB\" \"IjANBgkq\"", "say \"hi\"", "\"a \\\"quoted\\\" word\""] },
      { name = "@", type = "MX", values = ["10 mx1.example.net.", "20 mx2.example.net."] },
      { name = "www.example.com", type = "CNAME", values = ["example.com."] },
      { name = "api.example.com.", type = "A", values = ["203.0.113.10", "203.0.113.11"] },
      { name = "app", type = "A", target_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lb/providers/Microsoft.Network/publicIPAddresses/app" },
      { name = "@", type = "CAA", values = ["0 issue \"letsencrypt.org\""] },
      { name = "_sip._tcp", type = "SRV", values = ["10 5 5060 sip.example.com."] },
    ]
  }

  assert {
    condition     = azurerm_dns_zone.this[0].name == "example.com" && azurerm_resource_group.this[0].name == "example-com-dns"
    error_message = "The zone should be named after the normalized domain, in its own resource group."
  }

  assert {
    condition     = output.name_servers == tolist(["ns1-01.azure-dns.com.", "ns2-01.azure-dns.net."]) && output.dns_name == "example.com."
    error_message = "Name servers and the dotted domain should be output."
  }

  assert {
    condition = (
      azurerm_dns_txt_record.this["TXT @"].name == "@" &&
      one(azurerm_dns_txt_record.this["TXT @"].record).value == "v=spf1 -all" &&
      azurerm_dns_cname_record.this["CNAME www.example.com"].name == "www" &&
      azurerm_dns_cname_record.this["CNAME www.example.com"].record == "example.com." &&
      azurerm_dns_a_record.this["A api.example.com."].name == "api"
    )
    error_message = "Record names should be relative to the zone and TXT values unquoted."
  }

  assert {
    condition = toset([for record in azurerm_dns_txt_record.this["TXT sel._domainkey"].record : record.value]) == toset([
      "v=DKIM1; k=rsa; p=MIIBIjANBgkq",
      "say \"hi\"",
      "a \"quoted\" word",
    ])
    error_message = "Quoted TXT chunks should be joined and unescaped; unquoted values should be kept as written."
  }

  assert {
    condition = (
      toset([for record in azurerm_dns_mx_record.this["MX @"].record : "${record.preference} ${record.exchange}"]) == toset(["10 mx1.example.net.", "20 mx2.example.net."]) &&
      one(azurerm_dns_caa_record.this["CAA @"].record).tag == "issue" &&
      one(azurerm_dns_caa_record.this["CAA @"].record).value == "letsencrypt.org" &&
      one(azurerm_dns_srv_record.this["SRV _sip._tcp"].record).port == 5060
    )
    error_message = "MX, CAA, and SRV values should be split into their fields."
  }

  assert {
    condition     = azurerm_dns_a_record.this["A app"].records == null && azurerm_dns_a_record.this["A app"].target_resource_id != null
    error_message = "An alias record should use the target resource instead of values."
  }

  assert {
    condition     = output.record_fqdns["A app"] == "app.example.com." && output.record_fqdns["MX @"] == "example.com."
    error_message = "Record FQDNs should be output."
  }
}

run "private_zone_linked_to_networks" {
  command = plan

  variables {
    dns_name                          = "internal.example.com"
    private_zone_enabled              = true
    private_zone_registration_enabled = true
    private_zone_virtual_network_ids  = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod"]
    records = [
      { name = "db", type = "A", values = ["10.0.80.4"] },
      { name = "sel._domainkey", type = "TXT", values = ["\"v=DKIM1; p=MIIB\" \"IjAN\""] },
    ]
  }

  assert {
    condition     = one(azurerm_private_dns_txt_record.this["TXT sel._domainkey"].record).value == "v=DKIM1; p=MIIBIjAN"
    error_message = "Quoted TXT chunks should be joined in a private zone too."
  }

  assert {
    condition     = length(azurerm_dns_zone.this) == 0 && azurerm_private_dns_zone.this[0].name == "internal.example.com"
    error_message = "A private zone should be created instead of a public one."
  }

  assert {
    condition = alltrue([
      for link in azurerm_private_dns_zone_virtual_network_link.this : startswith(link.name, "acme-prod-") && link.registration_enabled
    ])
    error_message = "The private zone should be linked to the network with auto-registration."
  }

  assert {
    condition     = azurerm_private_dns_a_record.this["A db"].name == "db" && length(azurerm_dns_a_record.this) == 0
    error_message = "Records should go into the private zone."
  }

  assert {
    condition     = length(output.name_servers) == 0 && output.is_private_zone
    error_message = "A private zone has no name servers to delegate to."
  }
}

run "private_zone_requires_networks" {
  command = plan

  variables {
    dns_name             = "internal.example.com"
    private_zone_enabled = true
  }

  expect_failures = [azurerm_private_dns_zone.this]
}

run "private_zone_rejects_public_only_types" {
  command = plan

  variables {
    dns_name                         = "internal.example.com"
    private_zone_enabled             = true
    private_zone_virtual_network_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod"]
    records = [
      { name = "@", type = "CAA", values = ["0 issue \"letsencrypt.org\""] },
    ]
  }

  expect_failures = [output.record_fqdns]
}

run "existing_zone_valid_records" {
  command = plan

  variables {
    zone_creation_enabled    = false
    dns_name                 = "existing.example.com"
    zone_resource_group_name = "dns"
    records = [
      { name = "@", type = "MX", values = ["10 mx.example.net."] },
      { name = "app", type = "A", values = ["203.0.113.10"] },
      { name = "api.existing.example.com", type = "A", values = ["203.0.113.11"] },
    ]
  }

  assert {
    condition     = length(azurerm_dns_zone.this) == 0 && length(azurerm_resource_group.this) == 0
    error_message = "No zone or resource group should be created for an existing zone."
  }

  assert {
    condition = (
      azurerm_dns_mx_record.this["MX @"].resource_group_name == "dns" &&
      azurerm_dns_mx_record.this["MX @"].zone_name == "existing.example.com" &&
      azurerm_dns_a_record.this["A app"].name == "app" &&
      azurerm_dns_a_record.this["A api.existing.example.com"].name == "api"
    )
    error_message = "Records should go into the existing zone with relative names."
  }

  assert {
    condition     = output.name_servers == tolist(["ns1-02.azure-dns.com."])
    error_message = "The existing zone's name servers should be output."
  }
}

run "existing_zone_requires_resource_group" {
  command = plan

  variables {
    zone_creation_enabled = false
    dns_name              = "existing.example.com"
  }

  expect_failures = [data.azurerm_dns_zone.existing]
}

run "fully_qualified_record_outside_zone_fails" {
  command = plan

  variables {
    dns_name = "existing.example.com"
    records = [
      { name = "app.notexisting.example.com.", type = "A", values = ["203.0.113.10"] },
    ]
  }

  expect_failures = [output.record_fqdns]
}

run "equivalent_record_names_are_duplicates" {
  command = plan

  variables {
    dns_name = "example.com"
    records = [
      { name = "www", type = "A", values = ["203.0.113.10"] },
      { name = "www.example.com.", type = "A", values = ["203.0.113.11"] },
    ]
  }

  expect_failures = [output.record_fqdns]
}

run "values_and_alias_conflict" {
  command = plan

  variables {
    dns_name = "example.com"
    records = [
      {
        name               = "api"
        type               = "A"
        values             = ["203.0.113.10"]
        target_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/lb/providers/Microsoft.Network/publicIPAddresses/app"
      },
    ]
  }

  expect_failures = [var.records]
}

run "malformed_mx_value_fails" {
  command = plan

  variables {
    dns_name = "example.com"
    records = [
      { name = "@", type = "MX", values = ["mx.example.net."] },
    ]
  }

  expect_failures = [var.records]
}
