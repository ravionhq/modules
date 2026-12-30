# App Cluster Module

This module creates an App Cluster's ingress and routing layer: an internet-facing Network Load Balancer with a Ravion-managed wildcard domain and certificate (plus optional custom wildcard domains), in front of an **Amazon ECS Fargate** router service that forwards each app hostname to its sandbox and wakes a paused app when a request arrives for it.

The apps run in sandboxes on the sandbox pool of an existing execution environment in the same VPC. Requests travel from the browser to the load balancer, to an ECS Fargate router task, to the sandbox host, all inside your AWS account.

## What Terraform creates

| Resource | Purpose |
| --- | --- |
| Network Load Balancer | Internet-facing, cross-zone, with its own security group |
| TLS listener on 443 | Terminates TLS with the wildcard certificate and forwards to the router on TCP 8080 |
| TCP listener on 80 | Forwards to the router on TCP 8081, where plain HTTP is redirected to HTTPS |
| Two attachment listeners | On ports 8080 and 8081, which the load balancer's security group lets nobody reach. They put the target groups on the load balancer before the service exists, so the public listeners send traffic to the tasks only once they are healthy |
| Two IP target groups | IP targets (`awsvpc`) with `preserve_client_ip = false`, `proxy_protocol_v2 = true`, and a 30 second deregistration delay, health checked over plain HTTP on `/healthz`, port 8082 |
| ECS Cluster & Capacity Providers | Dedicated ECS cluster with `FARGATE` / `FARGATE_SPOT` capacity providers |
| ECS Fargate Task Definition & Service | Fargate service (ARM64 Graviton by default, read-only root filesystem, rolling deployments with circuit-breaker rollback) registered in both target groups |
| Application Auto Scaling | Target tracking on ECS CPU (70%) and memory (75%) utilization between `router_min_tasks` and `router_max_tasks` |
| CloudWatch Log Group | `/ecs/<name>-router` for router container logs |
| Wildcard certificate and DNS record | `*.<name>.<apex>` on Ravion's managed apex, issued through `ravion_aws_acm_certificate` and pointed at the load balancer |
| Custom domain certificate and domains | One certificate for every entry of `domains`, attached to the TLS listener beside the wildcard certificate, and one `ravion_domain` per entry pointed at the load balancer |
| Security groups & host ingress rule | One group for the load balancer, one for the router, and (when `sandbox_host_security_group_id` is set) a task-only group admitted to TCP 20000-20999 on sandbox hosts |
| Router IAM task & execution roles | Task role (`rvn-app-router-task-<name>`) scoped to `cloudwatch:PutMetricData` in `Ravion/AppRouter` (and verified via STS `GetCallerIdentity` at enrollment); execution role (`rvn-app-router-exec-<name>`) for CloudWatch Logs and private ECR pulls |
| Secrets role | Always created, named `rvn-ci-app-secrets-<module instance id>` under `/rvn-ci/`. Only the execution environment's sandbox hosts (`rvn-sandbox-host-<execution environment id>`) may assume it |

The module creates no sandbox pool, hosts or hosts' security group: those belong to the execution environment. A new router release is rolled out by Ravion, which starts a new ECS deployment: new tasks are healthy before the old ones drain, for 100 seconds.

## Usage

Inside Ravion, create a module instance of `rvn-aws-app-cluster`. The stack run supplies `module_instance_id`, `module_instance_given_id`, `ravion_api_url`, `sandbox_host_security_group_id` and the provider credentials.

Both router limits default to 1, so the service runs one task. Set equal limits for a fixed count or raise the maximum to allow automatic scaling. For high availability, use at least two tasks across multiple Availability Zones. This example starts with two tasks and scales up to ten.

```hcl
module "app_cluster" {
  source = "git::https://github.com/ravionhq/modules.git//compute/app_cluster?ref=rvn-aws-app-cluster@0.4.0"

  name                     = "apps"
  module_instance_id       = "minst_..."
  execution_environment_id = "ee_..."
  ravion_domain_name       = "apps"

  vpc_id            = module.vpc.vpc_id
  public_subnet_ids = module.vpc.public_subnet_ids
  router_subnet_ids = module.vpc.private_subnet_ids

  router_min_tasks = 2
  router_max_tasks = 10

  tags = {
    Environment = "staging"
  }
}
```

## Starting and stopping the router

Use the Apps tab or `ravion app stop-router <moduleInstanceId>` to reduce the ECS service to zero tasks. Apps become unreachable, but their sandboxes keep running until they go idle. The load balancer remains provisioned and billable. Use `ravion app start-router <moduleInstanceId>` to bring back the configured minimum. Terraform manages the scaling limits, not the desired count.

## Security groups

| Group | Inbound | Outbound |
| --- | --- | --- |
| Load balancer | TCP 443 and 80 from `ingress_cidr_blocks` | TCP 8080, 8081 and 8082 to the router's group |
| Router | TCP 8080, 8081 and 8082 from the load balancer's group | TCP 443 to any address; TCP 20000-20999 to each IPv4 range of the VPC |
| Task identity (when host ingress is managed) | None | None |

The task identity group gives ECS its own rule on the sandbox hosts. During an upgrade, Terraform can create that rule before Ravion retires the EC2 router and removes its legacy rule. The router group still controls task ingress and egress.

Because the IP target groups disable `preserve_client_ip` and enable HAProxy PROXY protocol v2, the router's security group remains strictly locked to the load balancer's security group while still seeing the real client IP for `X-Forwarded-For`.

## Requirements

| Name | Version |
|------|---------|
| opentofu/terraform | >= 1.10.0 |
| aws | >= 6.0 |
| ravion (`providers.ravion.com/ravion/ravion`) | = 0.0.3-rc.1, configured from `RAVION_BASE_URL` / `RAVION_API_KEY` |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| name | Name of the load balancer and the prefix of every other resource (1-32 characters) | `string` | n/a | yes |
| module_instance_id | Ravion module instance id (`minst_*`) of this App Cluster. Injected as `TF_VAR_module_instance_id` inside a stack run | `string` | n/a | yes |
| execution_environment_id | The Ravion execution environment whose sandbox pool runs the apps | `string` | n/a | yes |
| vpc_id | VPC of the load balancer and the router | `string` | n/a | yes |
| public_subnet_ids | Public subnets for the load balancer | `list(string)` | n/a | yes |
| router_subnet_ids | Subnets for the ECS Fargate router service: private ones with a NAT gateway, or public ones with `router_public_ip_enabled` | `list(string)` | n/a | yes |
| sandbox_host_security_group_id | Execution environment sandbox host security group ID; when set, Terraform manages the TCP 20000-20999 ingress rule from the router SG | `string` | `null` | no |
| router_public_ip_enabled | Give each router task a public IP address, for a router in public subnets | `bool` | `false` | no |
| router_image | Container image URI for the ECS Fargate router tasks | `string` | `"public.ecr.aws/a8z1i1r2/app-router:latest"` | no |
| router_cpu | Fargate CPU units per router task (256, 512, 1024, 2048, 4096) | `number` | `256` | no |
| router_memory | Fargate memory in MiB per router task | `number` | `512` | no |
| router_architecture | Fargate CPU architecture (`ARM64` or `X86_64`) | `string` | `"ARM64"` | no |
| router_min_tasks | Minimum ECS Fargate router tasks to keep running | `number` | `1` | no |
| router_max_tasks | Maximum ECS Fargate router tasks, at least `router_min_tasks` | `number` | `1` | no |
| router_use_spot | Run tasks beyond 1 on-demand base task on `FARGATE_SPOT` | `bool` | `false` | no |
| router_log_retention_days | CloudWatch Logs retention in days for router container logs (0 = never expire) | `number` | `30` | no |
| router_log_kms_key_id | Optional KMS key ARN for router CloudWatch Logs encryption | `string` | `null` | no |
| ecs_exec_enabled | Enable Amazon ECS Exec on router tasks for operator debugging | `bool` | `false` | no |
| ingress_cidr_blocks | IPv4 CIDR blocks allowed to reach the load balancer on 443 and 80 | `list(string)` | `["0.0.0.0/0"]` | no |
| ssl_policy | Security policy of the TLS listener | `string` | `"ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"` | no |
| secrets | Secrets the apps may read | `list(object({name = string, value_from = string}))` | `[]` | no |
| secret_kms_key_arns | Customer-managed KMS keys those secrets are encrypted with | `list(string)` | `[]` | no |
| ravion_api_url | Origin of the Ravion API (`TF_VAR_ravion_api_url` inside a stack run) | `string` | `null` | no |
| ravion_domain_name | Name leaf of the wildcard domain (`*.<name>.<apex>`) | `string` | `null` | no |
| module_instance_given_id | Default leaf of the wildcard domain (`TF_VAR_module_instance_given_id`) | `string` | `null` | no |
| domains | Custom wildcard domains attached to the load balancer (at most 10) | `list(string)` | `[]` | no |
| ravion_aws_account_id | Ravion AWS account record id | `string` | `null` | no |
| region | AWS region | `string` | `null` | no |
| tags | Tags to assign to all resources | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| wildcard_domain_name | The apex apps are served under, without `*.` |
| custom_domain_apexes | The custom wildcard domains without their `*.` |
| tls_listener_arn | ARN of the TLS listener |
| router_subnet_ids | The private subnets the ECS Fargate router runs in |
| router_security_group_id | ID of the router's security group |
| router_role_arn | ARN of the ECS task IAM role the router tasks assume and authenticate with |
| router_ecs_cluster_arn | ARN of the ECS cluster running the router service |
| router_ecs_cluster_name | Name of the ECS cluster running the router service |
| router_ecs_service_name | Name of the ECS Fargate service running the router tasks |
| router_log_group_name | Name of the CloudWatch log group for router container logs |
| app_secrets_role_arn | ARN of the role the apps' sandboxes read their secrets as |
| app_secrets | The secrets the apps may read |
| traffic_target_group_arn | ARN of the IP target group the TLS listener forwards to |
| redirect_target_group_arn | ARN of the IP target group the HTTP listener forwards to |
| certificate_arn | ARN of the wildcard certificate on the TLS listener |
| custom_domain_names | The custom wildcard domains attached to the load balancer |
| custom_certificate_arn | ARN of the certificate that covers the custom domains |
| load_balancer_arn | ARN of the load balancer |
| load_balancer_dns_name | DNS name of the load balancer |
| load_balancer_zone_id | Canonical hosted zone ID of the load balancer |
| load_balancer_security_group_id | ID of the load balancer's security group |
| load_balancer_arn_suffix | ARN suffix of the load balancer |
| traffic_target_group_arn_suffix | ARN suffix of the traffic target group |
| aws_account_id | AWS account ID where the resources are deployed |
| region | AWS region where the resources are deployed |

## Testing

```bash
tofu init -backend=false
tofu test
```

`tofu test` plans the module against mocked providers.
