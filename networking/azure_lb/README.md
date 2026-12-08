# Azure Load Balancer

Creates a passthrough Azure Standard Load Balancer: a public one with a static Standard public IP address, or an internal one with a private IP address from a subnet. It includes a backend pool, a health probe, load-balancing rules (one per port, or HA ports on an internal load balancer) with floating IP off, and the NSG rules that let health probes and clients reach the backends.

This is the Azure counterpart of `networking/nlb` and `networking/gcp_network_lb`. Like the GCP module, it is Terraform-only and has no module definition: it does nothing until a TCP/UDP workload module (a VM scale set or VMs) joins the backend pool.

## Differences from the GCP Network Load Balancer module

| GCP `networking/gcp_network_lb` | This module |
| --- | --- |
| Forwarding rule (up to 5 ports or all ports) | One load-balancing rule per port (frontend port can map to a different backend port), or one HA ports rule for protocol `All` (internal only) |
| `L3_DEFAULT` | `All` |
| Static address (`google_compute_address`) | Standard static public IP (`public_ip_id` to bring your own) or static/dynamic private IP |
| Instance groups / NEGs in `backends` | VMs and scale sets join through `backend_address_pool_id`; IP backends through `backend_addresses` |
| Regional health check | Health probe (`Tcp`, `Http`, `Https`) |
| Firewall rules for Google health checker ranges and clients | NSG rules in the backends' subnet NSG: `AzureLoadBalancer` service tag for probes, clients on the backend ports |
| `target_tags` / `target_service_accounts` | `backend_application_security_group_ids` |
| `session_affinity` | `load_distribution` |
| Failover backends, global access, network tier, connection draining, logging | Dropped: no equivalent on a Standard Load Balancer rule (internal load balancers are reachable from peered regions by default) |

## Usage

```hcl
module "game_lb" {
  source = "git::https://github.com/ravionhq/modules.git//networking/azure_lb?ref=v1.0.0"

  name                  = "game"
  azure_subscription_id = "00000000-0000-0000-0000-000000000000"
  location              = "eastus"

  protocol = "Udp"
  ports    = [{ port = 7777 }]

  # UDP cannot be probed directly
  health_probe = {
    protocol     = "Http"
    port         = 8080
    request_path = "/healthz"
  }

  network_security_group_name                = module.network.network_security_group_names["public"]
  network_security_group_resource_group_name = module.network.resource_group_name
}

resource "azurerm_linux_virtual_machine_scale_set" "game" {
  # ...
  network_interface {
    # ...
    ip_configuration {
      # ...
      subnet_id                              = module.network.public_subnet_id
      load_balancer_backend_address_pool_ids = [module.game_lb.backend_address_pool_id]
    }
  }
}

# Internal load balancer on all ports and protocols
module "internal_lb" {
  source = "git::https://github.com/ravionhq/modules.git//networking/azure_lb?ref=v1.0.0"

  name                           = "internal"
  azure_subscription_id          = "00000000-0000-0000-0000-000000000000"
  location                       = "eastus"
  internal_load_balancer_enabled = true
  subnet_id                      = module.network.private_subnet_id
  protocol                       = "All"
  health_probe                   = { port = 8080 }

  network_security_group_name                = module.network.network_security_group_names["private"]
  network_security_group_resource_group_name = module.network.resource_group_name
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
| name | Load balancer name and resource prefix (1-42 characters) | `string` | n/a | yes |
| azure_subscription_id | Subscription ID | `string` | n/a | yes |
| location | Region of the load balancer and backends | `string` | n/a | yes |
| resource_group_name | Resource group the module creates | `string` | `<name>-lb` | no |
| tags | Tags merged with `ManagedBy` and `Module` | `map(string)` | `{}` | no |
| internal_load_balancer_enabled | Internal instead of public | `bool` | `false` | no |
| subnet_id | Subnet of an internal frontend | `string` | `null` | for internal |
| private_ip_address | Static private IP of an internal frontend | `string` | `null` | no |
| public_ip_id | Existing Standard static public IP | `string` | `null` | no |
| zones | Frontend availability zones | `list(string)` | `[]` | no |
| protocol | `Tcp`, `Udp`, or `All` (HA ports, internal only) | `string` | `"Tcp"` | no |
| ports | `port` and optional `backend_port`; empty only for `All` | `list(object)` | `[]` | for Tcp/Udp |
| backend_addresses | IP backends (`name`, `ip_address`) | `list(object)` | `[]` | no |
| virtual_network_id | Virtual network of `backend_addresses` | `string` | `null` | with backend_addresses |
| load_distribution | `Default`, `SourceIP`, or `SourceIPProtocol` | `string` | `"Default"` | no |
| idle_timeout_minutes | TCP idle timeout (4-100) | `number` | `4` | no |
| tcp_reset_enabled | TCP reset on idle timeout | `bool` | `true` | no |
| outbound_snat_disabled | Disable outbound SNAT through a public frontend | `bool` | `true` | no |
| health_probe | `protocol`, `port`, `request_path`, `interval_seconds`, `unhealthy_threshold` | `object` | n/a | yes |
| nsg_rules_creation_enabled | Create probe and client NSG rules | `bool` | `true` | no |
| network_security_group_name | Backends' subnet NSG | `string` | `null` | when creating NSG rules |
| network_security_group_resource_group_name | Resource group of that NSG | `string` | `null` | when creating NSG rules |
| nsg_rule_priority | Probe rule priority; the client rule uses the next number | `number` | `1000` | no |
| ingress_source_address_prefixes | Client address ranges, or one service tag | `list(string)` | `Internet` / `VirtualNetwork` | no |
| backend_application_security_group_ids | Backend ASGs the NSG rules target | `list(string)` | `[]` | no |

## Outputs

| Name | Description |
| --- | --- |
| azure_subscription_id | Subscription ID |
| location | Region |
| resource_group_name | Resource group of the load balancer |
| ip_address | Address clients connect to |
| public_ip_id | Public IP ID (null for internal) |
| load_balancer_id | Load balancer ID |
| frontend_ip_configuration_name | Frontend name |
| backend_address_pool_id | Backend pool to join VMs and scale sets to |
| health_probe_id | Health probe ID |
| rule_ids | Load-balancing rules by port (or `ha-ports`) |
| security_rule_names | NSG rules created |

## Testing

```bash
tofu init -backend=false
tofu test
```
