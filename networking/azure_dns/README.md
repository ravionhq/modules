# Azure DNS

Creates an Azure DNS public zone or an Azure Private DNS zone linked to virtual networks (or uses an existing zone), and record sets in it, including alias records that follow an Azure resource such as a public IP address.

This is the Azure counterpart of `networking/route53` and `networking/gcp_dns` and backs the `rvn-azure-dns` module definition.

## Differences from the GCP Cloud DNS module

| GCP `networking/gcp_dns` | This module |
| --- | --- |
| `zone_name` resource name derived from the domain | Azure zones are named after their domain; an existing zone is found by `dns_name` + `zone_resource_group_name` |
| `private_visibility_networks` | `private_zone_virtual_network_ids` (one virtual network link each), optional auto-registration |
| `rrdatas` | `values` in zone file syntax, split into the fields Azure expects (MX, SRV, CAA) |
| Weighted and geolocation routing policies | Not available in Azure DNS zones; use Traffic Manager and alias the record to it with `target_resource_id` |
| DNSSEC, query logging, server policy | Not available through azurerm; dropped |
| — | Alias records (`target_resource_id`) for public A, AAAA, and CNAME |

## Usage

```hcl
module "dns" {
  source = "git::https://github.com/ravionhq/modules.git//networking/azure_dns?ref=v1.0.0"

  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus"
  dns_name              = "example.com"

  records = [
    { name = "@", type = "A", target_resource_id = module.lb.public_ip_id },
    { name = "www", type = "CNAME", values = ["example.com."] },
    { name = "@", type = "MX", values = ["10 mx1.example.net.", "20 mx2.example.net."] },
    { name = "@", type = "TXT", values = ["v=spf1 -all"] },
  ]
}

# Private zone linked to an existing network. Each link is keyed by its
# network ID, so the IDs must be known when planning: deploy the network first
# (as Ravion does) rather than creating it in the same run.
module "internal_dns" {
  source = "git::https://github.com/ravionhq/modules.git//networking/azure_dns?ref=v1.0.0"

  azure_subscription_id            = "00000000-0000-0000-0000-000000000000"
  location                         = "eastus"
  dns_name                         = "internal.example.com"
  private_zone_enabled             = true
  private_zone_virtual_network_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-prod-network/providers/Microsoft.Network/virtualNetworks/acme-prod"]
}
```

## Requirements

| Name | Version |
| --- | --- |
| opentofu/terraform | >= 1.10.0 |
| azurerm | >= 4.65, < 5.0 |

## Inputs

| Name | Description | Type | Default | Required |
| --- | --- | --- | --- | --- |
| azure_subscription_id | Subscription that owns the zone | `string` | n/a | yes |
| location | Region of the created resource group (zones are global) | `string` | n/a | yes |
| resource_group_name | Resource group the module creates for a new zone | `string` | `<domain>-dns` | no |
| tags | Tags merged with `ManagedBy` and `Module` | `map(string)` | `{}` | no |
| zone_creation_enabled | Create a zone; false to use an existing one | `bool` | `true` | no |
| dns_name | Domain the zone serves (and the existing zone's name) | `string` | n/a | yes |
| zone_resource_group_name | Resource group of an existing zone | `string` | `null` | for existing zones |
| private_zone_enabled | Azure Private DNS zone instead of a public zone | `bool` | `false` | no |
| private_zone_virtual_network_ids | Virtual networks to link a created private zone to | `list(string)` | `[]` | for created private zones |
| private_zone_registration_enabled | Auto-register VMs of the linked networks | `bool` | `false` | no |
| records | Record sets (`name`, `type`, `ttl`, `values` or `target_resource_id`) | `list(object)` | `[]` | no |

## Outputs

| Name | Description |
| --- | --- |
| azure_subscription_id | Subscription ID |
| resource_group_name | Resource group of the zone |
| zone_id | Zone resource ID |
| zone_name | Zone name (the domain) |
| dns_name | Domain with a trailing dot |
| name_servers | Name servers to delegate to (empty for private zones) |
| is_private_zone | Whether the zone is private |
| virtual_network_link_ids | Private zone links by virtual network ID |
| record_fqdns | Map of record keys to fully qualified names |

## Testing

```bash
tofu init -backend=false
tofu test
```
