# Azure Virtual Network

Creates an Azure virtual network in a resource group the module owns, with private, public, database, and private endpoint subnets, a NAT gateway with static public IP addresses, a network security group on every subnet, application security groups and extra NSG rules, Private Link DNS zones linked to the network, virtual network peering, and virtual network flow logs.

This is the Azure counterpart of `networking/vpc` and `networking/gcp_vpc` and backs the `rvn-azure-network` module definition.

## Mapping from the GCP and AWS network modules

| AWS `networking/vpc` | GCP `networking/gcp_vpc` | This module |
| --- | --- | --- |
| `vpc_id` | `network_id` | `vnet_id` / `vnet_name` |
| `private_subnet_ids` (one per AZ) | `subnetwork_id` (one per region) | `private_subnet_id` (one subnet spans all zones) |
| `public_subnet_ids` | none | `public_subnet_id` |
| database subnet group | Private Service Access range | `database_subnet_id` (delegated to PostgreSQL or MySQL flexible servers) |
| interface endpoints | Private Google Access | `private_endpoints_subnet_id` + `private_dns_zone_ids`, plus service endpoints |
| NAT gateway + EIP | Cloud NAT + static addresses | NAT gateway + Standard static public IPs |
| security groups | firewall rules, network tags | NSG per subnet, `security_rules`, application security groups |
| VPC peering | VPC Network Peering | virtual network peering |
| VPC flow logs | subnetwork flow logs | Network Watcher virtual network flow logs |

GKE pods and services secondary ranges have no Azure equivalent: use Azure CNI Overlay for AKS, which takes pod addresses from a range outside the VNet. Proxy-only subnetworks, dynamic routing mode, and multiple regions per network have no Azure meaning either: a VNet is regional, so create one per region and peer them.

## Address plan

`vnet_cidr` (default `10.0.0.0/16`) is split into 16 blocks:

| Subnet | Blocks | Default |
| --- | --- | --- |
| private | 0-3 | `10.0.0.0/18` |
| public | 4 | `10.0.64.0/20` |
| database | 5 | `10.0.80.0/20` |
| private-endpoints | 6 | `10.0.96.0/20` |

Blocks 7-15 stay free for later subnets (Application Gateway, Bastion, VPN gateway). Turning a tier off keeps the other tiers' ranges.

## Usage

```hcl
module "network" {
  source = "git::https://github.com/ravionhq/modules.git//networking/azure_vnet?ref=v1.0.0"

  name                  = "acme-prod"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus"

  application_security_groups = ["ssh"]

  security_rules = {
    bastion-ssh = {
      priority                                = 200
      ports                                   = ["22"]
      source_address_prefixes                 = ["203.0.113.0/24"]
      destination_application_security_groups = ["ssh"]
      subnets                                 = ["private"]
    }
  }

  tags = {
    Environment = "production"
  }
}

# PostgreSQL flexible server with private access
resource "azurerm_postgresql_flexible_server" "db" {
  # ...
  delegated_subnet_id           = module.network.database_subnet_id
  public_network_access_enabled = false
}

# Key Vault private endpoint
resource "azurerm_private_endpoint" "vault" {
  # ...
  subnet_id = module.network.private_endpoints_subnet_id

  private_dns_zone_group {
    name                 = "vault"
    private_dns_zone_ids = [module.network.private_dns_zone_ids["privatelink.vaultcore.azure.net"]]
  }
}
```

## Requirements

| Name | Version |
| --- | --- |
| opentofu/terraform | >= 1.10.0 |
| azurerm | >= 4.65, < 5.0 |

The provider authenticates from the environment. On a Ravion runner that is the VM's user-assigned managed identity (`ARM_USE_MSI`, `ARM_CLIENT_ID`, `ARM_TENANT_ID`, `ARM_SUBSCRIPTION_ID`); the subscription is always `azure_subscription_id`.

## Inputs

| Name | Description | Type | Default | Required |
| --- | --- | --- | --- | --- |
| name | Network name and resource name prefix (1-30 characters) | `string` | n/a | yes |
| azure_subscription_id | Subscription to create the network in | `string` | n/a | yes |
| location | Azure region | `string` | n/a | yes |
| resource_group_name | Resource group the module creates | `string` | `<name>-network` | no |
| tags | Tags merged with `ManagedBy` and `Module` | `map(string)` | `{}` | no |
| vnet_cidr | Address space, /8 to /24 | `string` | `"10.0.0.0/16"` | no |
| public_subnet_enabled | Create the public subnet | `bool` | `true` | no |
| database_subnet_enabled | Create the database subnet | `bool` | `true` | no |
| database_subnet_delegation | `postgresql`, `mysql`, or `none` | `string` | `"postgresql"` | no |
| subnet_service_endpoints | Service endpoints on the public and private subnets | `list(string)` | `["Microsoft.Storage", "Microsoft.KeyVault"]` | no |
| nat_enabled | NAT gateway for the public and private subnets | `bool` | `true` | no |
| nat_public_ip_count | Static public IPs the module creates (0-16) | `number` | `1` | no |
| nat_public_ip_ids | Existing public IP IDs to use instead | `list(string)` | `[]` | no |
| nat_idle_timeout_minutes | NAT idle timeout (4-120) | `number` | `4` | no |
| nat_zones | Zone of the NAT gateway, one item at most | `list(string)` | `[]` | no |
| private_endpoints_enabled | Private endpoints subnet and Private Link DNS zones | `bool` | `true` | no |
| private_dns_zones | Private Link zones to create and link | `list(string)` | Blob, Key Vault, ACR, Redis, PostgreSQL | no |
| flow_logs_enabled | Virtual network flow logs through Network Watcher | `bool` | `false` | no |
| flow_logs_storage_account_id | Existing storage account for flow logs | `string` | `null` | no |
| flow_logs_retention_days | Days to keep flow logs; 0 forever | `number` | `90` | no |
| network_watcher_name | Network Watcher of the region | `string` | `NetworkWatcher_<location>` | no |
| network_watcher_resource_group_name | Resource group of the Network Watcher | `string` | `"NetworkWatcherRG"` | no |
| application_security_groups | Application security groups to create, by short name | `list(string)` | `[]` | no |
| security_rules | Extra NSG rules per subnet tier | `map(object)` | `{}` | no |
| vnet_peerings | Virtual network peerings | `map(object)` | `{}` | no |

## Outputs

| Name | Description |
| --- | --- |
| azure_subscription_id | Subscription ID |
| location | Region |
| resource_group_name / resource_group_id | Resource group of the network |
| vnet_id / vnet_name / vnet_cidr | Virtual network |
| private_subnet_id / _name / _cidr | Private subnet |
| public_subnet_id / _name / _cidr | Public subnet (null when off) |
| database_subnet_id / _name / _cidr | Database subnet (null when off) |
| private_endpoints_subnet_id / _name / _cidr | Private endpoints subnet (null when off) |
| subnet_ids / subnet_names / subnet_cidrs | Maps by tier |
| network_security_group_ids / _names | NSGs by tier |
| application_security_group_ids | Application security groups by short name |
| security_rule_names | NSG rules by `<tier>/<key>` |
| nat_gateway_id | NAT gateway (null when off) |
| nat_public_ip_addresses / nat_public_ip_ids | NAT public IPs |
| private_dns_zone_ids | Private Link zones by name |
| vnet_peering_ids | Peerings by key |
| flow_log_id / flow_logs_storage_account_id | Flow logs (null when off) |

## Testing

```bash
tofu init -backend=false
tofu test
```
