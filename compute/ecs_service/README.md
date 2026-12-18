# ECS Service Module

This module creates an Amazon ECS service with a placeholder task definition, load balancer integration, auto scaling, and service discovery. It supports the native ECS deployment strategies: rolling, blue/green, linear, and canary.

**Note:** This module provisions infrastructure with a placeholder container (hello-world). The Flightcontrol deploy manager deploys the actual application by registering task definitions and calling UpdateService with the authoritative `deploymentConfiguration` (strategy, bake times, pause lifecycle hooks) on every deploy.

For ALB attachments, the module provisions the production + alternate target-group pair, ECS infrastructure role, and `load_balancer.advanced_configuration`, so deployment strategy remains a per-deployment decision. The rolling-only `nlb_listeners` shape instead creates one target group per listener and omits traffic-shift infrastructure. ALB traffic-shift deployments require a single production listener rule. `deployment_type` only seeds the strategy at create time.

## Features

- ECS service with configurable native deployment strategies (rolling, blue/green, linear, canary)
- Placeholder task definition (hello-world) - the external deployment controller updates with the actual application
- IAM roles for task execution and task roles with optional ECS Exec support
- Security group for ECS tasks with configurable ingress rules
- Target group creation for ALB/NLB integration
- Listener rule configuration for path-based and host-based routing
- One or more NLB listeners with per-listener container ports and TLS support for rolling deployments
- Application Auto Scaling with target tracking and scheduled scaling
- AWS Cloud Map service discovery integration
- Native traffic-shift deployment infrastructure for ALB attachments
- Support for EFS and Docker volume configurations
- Capacity provider strategy support for mixed Fargate/EC2 deployments

## Usage

### Basic Fargate Service

```hcl
module "ecs_cluster" {
  source = "git::https://github.com/ravionhq/ravion-modules.git//compute/ecs_cluster?ref=v1.0.0"

  name               = "my-cluster"
  vpc_id             = "vpc-12345678"
  private_subnet_ids = ["subnet-1a2b3c4d", "subnet-5e6f7g8h"]
  public_subnet_ids  = ["subnet-public-1", "subnet-public-2"]

  public_alb_enabled       = true
  public_alb_https_enabled = true
  public_alb_certificate_arns = ["arn:aws:acm:us-east-1:123456789012:certificate/abc123"]
}

module "api_service" {
  source = "git::https://github.com/ravionhq/ravion-modules.git//compute/ecs_service?ref=v1.0.0"

  name        = "api"
  cluster_arn = module.ecs_cluster.cluster_arn
  vpc_id      = "vpc-12345678"
  subnet_ids  = ["subnet-1a2b3c4d", "subnet-5e6f7g8h"]

  # Task configuration
  task_cpu       = 256
  task_memory    = 512
  container_port = 80  # Port for the placeholder container

  # Load balancer
  load_balancer_attachment = {
    target_group = {
      port     = 80
      protocol = "HTTP"
      health_check = {
        path = "/"
      }
    }
    listener_rules = [{
      listener_arn = module.ecs_cluster.public_alb_https_listener_arn
      conditions = [{
        type   = "path-pattern"
        values = ["/api/*"]
      }]
    }]
  }

  # Auto scaling
  auto_scaling = {
    min_capacity = 1
    max_capacity = 10
    target_tracking = [{
      policy_name       = "cpu"
      target_value      = 70
      predefined_metric = "ECSServiceAverageCPUUtilization"
    }]
  }
}

# After infrastructure is provisioned, deploy the actual application via your external deployment controller
```

### Blue/Green Deployment

```hcl
module "api_service" {
  source = "git::https://github.com/ravionhq/ravion-modules.git//compute/ecs_service?ref=v1.0.0"

  name            = "api"
  cluster_arn     = module.ecs_cluster.cluster_arn
  vpc_id          = "vpc-12345678"
  subnet_ids      = ["subnet-1a2b3c4d", "subnet-5e6f7g8h"]
  deployment_type = "blue_green"

  task_cpu       = 512
  task_memory    = 1024
  container_port = 8080

  load_balancer_attachment = {
    target_group = {
      port     = 8080
      protocol = "HTTP"
    }
    listener_rules = [{
      listener_arn = module.ecs_cluster.public_alb_https_listener_arn
      conditions = [{
        type   = "host-header"
        values = ["api.example.com"]
      }]
    }]
  }
}

# Target groups + ECS infrastructure role for the traffic shift:
# module.api_service.production_target_group_arn
# module.api_service.alternate_target_group_arn
# module.api_service.ecs_infrastructure_role_arn
```

### With Service Discovery

```hcl
resource "aws_service_discovery_private_dns_namespace" "main" {
  name = "internal.local"
  vpc  = "vpc-12345678"
}

module "backend_service" {
  source = "git::https://github.com/ravionhq/ravion-modules.git//compute/ecs_service?ref=v1.0.0"

  name        = "backend"
  cluster_arn = module.ecs_cluster.cluster_arn
  vpc_id      = "vpc-12345678"
  subnet_ids  = ["subnet-1a2b3c4d", "subnet-5e6f7g8h"]

  task_cpu       = 256
  task_memory    = 512
  container_port = 3000

  # No load balancer, just service discovery
  load_balancer_attachment = null

  service_discovery = {
    namespace_id = aws_service_discovery_private_dns_namespace.main.id
  }
}

# Service is now accessible at: backend.internal.local
```

### With NLB (TCP/TLS)

```hcl
module "tcp_service" {
  source = "git::https://github.com/ravionhq/ravion-modules.git//compute/ecs_service?ref=v1.0.0"

  name        = "tcp-service"
  cluster_arn = module.ecs_cluster.cluster_arn
  vpc_id      = "vpc-12345678"
  subnet_ids  = ["subnet-1a2b3c4d", "subnet-5e6f7g8h"]

  task_cpu       = 512
  task_memory    = 1024
  container_port = 5000

  load_balancer_attachment = {
    target_group = {
      port     = 5000
      protocol = "TCP"
    }
    nlb_listeners = [{
      nlb_arn         = aws_lb.nlb.arn
      port            = 5000
      protocol        = "TCP"
      container_port  = 5000
      target_protocol = "TCP"
    }]
  }
}
```

### With Auto Scaling and Scheduled Actions

```hcl
module "worker_service" {
  source = "git::https://github.com/ravionhq/ravion-modules.git//compute/ecs_service?ref=v1.0.0"

  name        = "worker"
  cluster_arn = module.ecs_cluster.cluster_arn
  vpc_id      = "vpc-12345678"
  subnet_ids  = ["subnet-1a2b3c4d", "subnet-5e6f7g8h"]

  task_cpu       = 1024
  task_memory    = 2048
  container_port = 8080

  auto_scaling = {
    min_capacity = 2
    max_capacity = 50

    target_tracking = [
      {
        policy_name       = "cpu"
        target_value      = 70
        predefined_metric = "ECSServiceAverageCPUUtilization"
      },
      {
        policy_name       = "memory"
        target_value      = 80
        predefined_metric = "ECSServiceAverageMemoryUtilization"
      }
    ]

    scheduled = [
      {
        name         = "scale-up-morning"
        schedule     = "cron(0 9 ? * MON-FRI *)"
        min_capacity = 10
        max_capacity = 50
        timezone     = "America/New_York"
      },
      {
        name         = "scale-down-evening"
        schedule     = "cron(0 18 ? * MON-FRI *)"
        min_capacity = 2
        max_capacity = 10
        timezone     = "America/New_York"
      }
    ]
  }
}
```

### Minimal Configuration

```hcl
module "worker_service" {
  source = "git::https://github.com/ravionhq/ravion-modules.git//compute/ecs_service?ref=v1.0.0"

  name        = "worker"
  cluster_arn = module.ecs_cluster.cluster_arn
  vpc_id      = "vpc-12345678"
  subnet_ids  = ["subnet-1a2b3c4d", "subnet-5e6f7g8h"]

  # Uses defaults: 256 CPU, 512 MiB memory, port 80
  # Placeholder hello-world container will be deployed initially
  # The external deployment controller will update with the actual worker container
}
```

## Requirements

| Name | Version |
|------|---------|
| opentofu/terraform | >= 1.10.0 |
| aws | >= 6.21 |
| ravion (`providers.ravion.com/ravion/ravion`) | = 0.0.3-rc.1 — exercised only when `cluster_parent_fqdn` is set; configured from `RAVION_BASE_URL` / `RAVION_API_KEY` |

## Inputs

### General

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| name | Name for the ECS service and related resources | `string` | n/a | yes |
| tags | Map of tags to assign to resources | `map(string)` | `{}` | no |

### Network

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| vpc_id | VPC ID where the service will run | `string` | n/a | yes |
| subnet_ids | Subnet IDs for ECS tasks | `list(string)` | n/a | yes |
| public_ip_assignment_enabled | Assign public IP to tasks (for Fargate in public subnets without NAT) | `bool` | `false` | no |
| security_group_ids | Additional security group IDs to attach | `list(string)` | `[]` | no |
| allowed_cidr_blocks | CIDR blocks allowed to access the service | `list(string)` | `[]` | no |

### ECS Cluster

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| cluster_arn | ECS cluster ARN | `string` | n/a | yes |

### Task Definition

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| task_cpu | CPU units for the task (256, 512, 1024, 2048, 4096, 8192, 16384) | `number` | `256` | no |
| task_memory | Memory (MiB) for the task (512-122880) | `number` | `512` | no |
| task_ephemeral_storage_size_gib | Ephemeral storage size in GiB for Fargate tasks (null = AWS default 20 GiB; set value must be 21-200 GiB) | `number` | `null` | no |
| container_port | Port for the placeholder container | `number` | `80` | no |
| launch_type | Launch type (FARGATE or EC2) | `string` | `"FARGATE"` | no |
| network_mode | Docker networking mode (awsvpc, bridge, host, none) | `string` | `"awsvpc"` | no |
| requires_compatibilities | Launch type compatibility requirements | `list(string)` | `["FARGATE"]` | no |
| runtime_platform | Runtime platform configuration (OS family, CPU architecture) | `object` | `{}` | no |
| volumes | List of volume definitions (EFS or Docker) | `list(object)` | `[]` | no |

### CloudWatch Logs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| log_retention_days | Days to retain CloudWatch logs (0 = retain indefinitely) | `number` | `30` | no |
| log_kms_key_id | KMS key ARN for encrypting the log group (null = default encryption) | `string` | `null` | no |

### CloudWatch Alarms

CloudWatch alarms are enabled by default. Set the creation toggle to `false` only when equivalent monitoring exists elsewhere. Existing explicit opt-outs remain disabled. Upgrading creates alarms on the next apply and incurs CloudWatch charges. Configure SNS action ARNs or an external EventBridge relay for notifications.

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| cloudwatch_alarms_creation_enabled | Create service CPU, memory, running task, and target group health alarms | `bool` | `true` | no |
| cloudwatch_alarm_cpu_threshold | Average CPUUtilization (%) above which the alarm fires | `number` | `80` | no |
| cloudwatch_alarm_memory_threshold | Average MemoryUtilization (%) above which the alarm fires | `number` | `80` | no |
| cloudwatch_alarm_running_tasks_minimum | Alarm when Container Insights RunningTaskCount drops below this | `number` | `1` | no |
| cloudwatch_alarm_unhealthy_hosts_threshold | UnHealthyHostCount (max) above which the alarm fires; ALB and NLB attachments | `number` | `0` | no |
| cloudwatch_alarm_target_5xx_threshold | HTTPCode_Target_5XX_Count (sum) above which the alarm fires; ALB only | `number` | `10` | no |
| cloudwatch_alarm_target_response_time_threshold | Average TargetResponseTime (seconds) above which the alarm fires; ALB only | `number` | `1` | no |
| cloudwatch_alarm_evaluation_periods | Consecutive periods the threshold must be breached | `number` | `2` | no |
| cloudwatch_alarm_period | Period in seconds (60, 300, 900, 3600) | `number` | `300` | no |
| cloudwatch_alarm_actions | ARNs notified on ALARM | `list(string)` | `[]` | no |
| cloudwatch_ok_actions | ARNs notified on OK | `list(string)` | `[]` | no |

### IAM

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| execution_role_arn | Existing execution role ARN (creates one if null) | `string` | `null` | no |
| task_role_arn | Existing task role ARN (creates one if null) | `string` | `null` | no |
| execution_role_policies | Additional policies for execution role | `list(string)` | `[]` | no |
| task_role_policies | Policies to attach to task role | `list(string)` | `[]` | no |

### Service Configuration

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| desired_count | Desired number of tasks (0 for infrastructure-first) | `number` | `0` | no |
| deployment_type | Initial deployment strategy for direct Terraform use; Ravion stacks use rolling and set blue_green/linear/canary per deploy via UpdateService | `string` | `"rolling"` | no |
| deployment_strategy_config | Initial bake/canary/linear tuning for direct Terraform use; Ravion stacks set this per deploy through the deploy manager | `object` | `{}` | no |
| traffic_shift_bake_time_in_minutes | Bake time of the blue_green/linear/canary deploys the deploy manager runs. Only validates `alb_group_stickiness_duration`; Ravion stacks pass the form's bake time because they provision with `deployment_type = rolling`. Null falls back to `deployment_strategy_config.bake_time_in_minutes` for a native `deployment_type`, and skips the check otherwise | `number` | `null` | no |
| alb_group_stickiness_duration | ALB group stickiness duration (seconds, `AWSALBTG` cookie) on the production and test listener rules when the target groups are sticky. Must be at most `max(1, bake time × 60)` with a traffic-shift strategy. See [ALB group stickiness](#alb-group-stickiness) | `number` | `1` | no |
| test_listener_rule_arn | Optional ALB listener rule ARN for test traffic during blue/green validation when the module-created green listener rule is not enabled | `string` | `null` | no |
| green_alb_listener_rule_enabled | Create a dedicated ALB listener rule that routes test traffic to the green (alternate) target group during native traffic-shift deployments, so the new revision can be validated before production traffic shifts. ALB-only; no effect for NLB services | `bool` | `true` | no |
| test_traffic_condition_type | Which request attribute distinguishes test traffic for the green rule: `header` (test_header_name/value) or `query-string` (test_query_string_key/value). One type per service — ALB AND-combines conditions and ECS wires exactly one test rule, so genuine "header OR query-string" matching is not possible natively | `string` | `"query-string"` | no |
| test_header_name | HTTP header name that routes test traffic to the green target group when test_traffic_condition_type is `header` | `string` | `"X-Ravion-Test"` | no |
| test_header_value | Value paired with test_header_name when test_traffic_condition_type is `header` | `string` | `"1"` | no |
| test_query_string_key | Query-string key that routes test traffic to the green target group when test_traffic_condition_type is `query-string` (e.g. `?__x-rvn-test__=1`) | `string` | `"__x-rvn-test__"` | no |
| test_query_string_value | Value paired with test_query_string_key when test_traffic_condition_type is `query-string` | `string` | `"1"` | no |
| deployment_minimum_healthy_percent | Minimum healthy percent during deployment | `number` | `100` | no |
| deployment_maximum_percent | Maximum percent during deployment | `number` | `200` | no |
| execute_command_enabled | Enable ECS Exec for debugging | `bool` | `false` | no |
| new_deployment_forcing_enabled | Force a new deployment | `bool` | `false` | no |
| steady_state_wait_enabled | Wait for service to reach steady state | `bool` | `true` | no |
| health_check_grace_period_seconds | Grace period for LB health checks | `number` | `0` | no |
| ecs_managed_tags_enabled | Enable ECS managed tags | `bool` | `true` | no |
| propagate_tags | Propagate tags from SERVICE or TASK_DEFINITION | `string` | `"SERVICE"` | no |
| platform_version | Fargate platform version | `string` | `"LATEST"` | no |
| capacity_provider_strategies | Capacity provider strategies | `list(object)` | `[]` | no |

### Deployment Circuit Breaker

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| deployment_circuit_breaker | Circuit breaker configuration (enable, rollback) | `object` | `{enable=true, rollback=true}` | no |

### Load Balancer

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| load_balancer_attachment | Load balancer configuration including target group, listener rules, and NLB listeners | `object` | `null` | no |

The `load_balancer_attachment` object includes:
- `enabled` - Enable load balancer attachment (default: true)
- `target_group` - Target group configuration (port, protocol, health_check, stickiness, preserve_client_ip, load_balancing_cross_zone_enabled). `preserve_client_ip` applies to NLB TCP and TLS target groups only; UDP target groups always preserve client IPs and ALB target groups ignore it. `load_balancing_cross_zone_enabled` accepts `"use_load_balancer_configuration"`, `"true"`, or `"false"` (null keeps the AWS default of inheriting the load balancer setting).
- `listener_rules` - ALB listener rules with conditions. Each rule accepts an optional `priority` (1-50000); when omitted, the next available priority after the current highest rule on the listener is assigned at apply time. When the green test rule is enabled (ALB traffic-shift deployments), the test rule and the first listener rule always occupy adjacent priority slots: an explicit `priority` puts the production rule there with the test rule one slot ahead, and an omitted `priority` lets the pair land on the next two free slots so multiple services can share a listener without colliding.
- `nlb_listeners` - Rolling-only NLB listener configurations. Each item defines an NLB ARN, listener port and protocol, container port, target protocol, and optional TLS settings. Listener and container ports must be unique, and ECS supports at most five listeners per service. Configure the complete list when creating the service; changing it later requires replacing the ECS service because its load balancer attachments are deployment-managed.
- `container_name` / `container_port` - Override container to attach

### Ravion-managed domains

Set when the cluster was created with `use_ravion_managed_domains` (pipe the cluster outputs). The service serves the configured `domains` list, normalized and deduplicated in order, followed by the default Ravion domain `<ravion_domain_name>.<cluster apex>` while `ravion_domain_enabled` is true. Turning the default off requires at least one custom domain. Ravion manages certificates and listener rules; add the provided custom-domain DNS records at your DNS provider. Caller `listener_rules` are ignored in this mode. Without managed domains, attach certificates on the cluster and configure listener rules on the service.

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| cluster_parent_fqdn | Cluster wildcard apex (`ecs_cluster.ravion_cluster_domain_fqdn`). Setting it enables managed domains for the service | `string` | `null` | no |
| cluster_https_listener_arn | Cluster ALB HTTPS listener the host-header rules attach to (`public_alb_https_listener_arn` or `private_alb_https_listener_arn`) | `string` | `null` | no |
| ravion_domain_enabled | Serve the default Ravion domain alongside the custom domains. False requires at least one custom domain | `bool` | `true` | no |
| ravion_domain_name | Subdomain of the default Ravion domain; falls back to the module given ID or service name | `string` | `null` | no |
| domains | Custom domains, served ahead of the default Ravion domain. Up to 10 custom domains, or 5 total hostnames with native traffic-shift deployments | `list(string)` | `[]` | no |
| cluster_alb_dns_name / cluster_alb_zone_id | ALB the custom-domain routing records point at | `string` | `null` | no |
| ravion_listener_rule_priority | Listener rule priority (1-50000); 0 derives one from the service name | `number` | `0` | no |
| ravion_aws_account_id / ravion_aws_region | Account record id and region for the per-service certificate | `string` | `null` | no |
| module_instance_id / module_instance_given_id | Ravion module instance id and given id (injected by the runner as `TF_VAR_*`) | `string` | `null` | no |

### Auto Scaling

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| auto_scaling | Auto scaling configuration | `object` | `null` | no |

The `auto_scaling` object includes:
- `enabled` - Enable auto scaling (default: true)
- `min_capacity` / `max_capacity` - Capacity limits. `min_capacity` must not exceed `max_capacity`. Set both to 0 to stop the service without destroying it; Application Auto Scaling scales the tasks in to 0
- `target_tracking` - List of target tracking policies (predefined or custom metrics)
- `scheduled` - List of scheduled scaling actions with cron expressions

### Service Discovery

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| service_discovery | Cloud Map service discovery config | `object` | `null` | no |

The `service_discovery` object includes:
- `namespace_id` - Cloud Map namespace ID
- `dns_record_type` - DNS record type (A or SRV, default: A)
- `dns_ttl` - DNS TTL in seconds (default: 10)
- `routing_policy` - Routing policy (MULTIVALUE or WEIGHTED)
- `health_check_custom_config` - Custom health check configuration

## Outputs

### ECS Service

| Name | Description |
|------|-------------|
| service_id | The ID of the ECS service |
| service_arn | The ARN of the ECS service |
| service_name | The name of the ECS service |
| service_cluster | The cluster ARN where the service is running |

### Task Definition

| Name | Description |
|------|-------------|
| task_definition_arn | The ARN of the task definition |
| task_definition_family | The family of the task definition |
| task_definition_revision | The revision of the task definition |

### IAM Roles

| Name | Description |
|------|-------------|
| execution_role_arn | The ARN of the execution role |
| execution_role_name | The name of the execution role (null if external) |
| task_role_arn | The ARN of the task role |
| task_role_name | The name of the task role (null if external) |

### Security Group

| Name | Description |
|------|-------------|
| security_group_id | The ID of the service security group |
| security_group_arn | The ARN of the service security group |

### Target Groups

A production (tg-1) + alternate (tg-2) pair exists for ALB attachments. Rolling-only NLB attachments create one production target group per listener and no alternate.

| Name | Description |
|------|-------------|
| production_target_group_arn | Production target group ARN (null if LB disabled) |
| production_target_group_name | Production target group name |
| alternate_target_group_arn | Alternate target group ARN ECS shifts traffic to during native deployments |
| alternate_target_group_name | Alternate target group name |
| target_group_arn | Alias of production_target_group_arn |
| target_group_arn_suffix | Production target group ARN suffix for CloudWatch metrics |
| target_group_arns | Map of all target group ARNs, including additional NLB listener target groups |
| ecs_infrastructure_role_arn | IAM role ECS assumes to manage listener wiring during native traffic-shift deployments |
| production_listener_rule_arn | Production ALB listener rule (or primary NLB listener) ECS rewrites during traffic shifts |
| test_listener_rule_arn | Test listener rule ECS rewrites during the TEST_TRAFFIC_SHIFT stages (null if none) |
| listener_rule_group_stickiness_duration | Group stickiness DurationSeconds the deploy manager applies to the existing production and test rules before each deploy: N > 0 = on with N seconds, 0 = off, null = no ALB listener rule (NLB or no LB) |

### NLB Listener

| Name | Description |
|------|-------------|
| nlb_listener_arn | Primary NLB listener ARN (null if not using NLB) |
| nlb_listener_arns | Map of NLB listener ports to listener ARNs |
| nlb_target_group_arns | Map of NLB listener ports to production target group ARNs |

### Load Balancer

| Name | Description |
|------|-------------|
| load_balancer_arn | ARN of the load balancer the service is attached to (null if no LB attachment) |
| load_balancer_dns_name | DNS name of the attached load balancer, usable as a CloudFront or DNS origin |
| load_balancer_zone_id | Canonical hosted zone ID of the attached load balancer, for Route53 alias records |

### Ravion-managed domains

| Name | Description |
|------|-------------|
| ravion_domain_fqdn / ravion_domain_url | Primary managed FQDN (first custom domain, otherwise the default Ravion domain) and its HTTPS URL; null without managed domains |
| ravion_domain_fqdns | Every FQDN the service serves: custom domains followed by the default Ravion domain when it is on |
| ravion_custom_cert_arn | ACM ARN of the per-service certificate covering custom domains; null when there are none |

### Auto Scaling

| Name | Description |
|------|-------------|
| autoscaling_target_arn | Application Auto Scaling target ARN |
| autoscaling_policies | Map of scaling policy ARNs |

### Service Discovery

| Name | Description |
|------|-------------|
| service_discovery_arn | Cloud Map service ARN |
| service_discovery_id | Cloud Map service ID |

### Container Information

| Name | Description |
|------|-------------|
| container_name | The name of the primary container |
| container_port | The port of the primary container |

### CloudWatch Logs

| Name | Description |
|------|-------------|
| log_group_name | The name of the CloudWatch log group used by the task |
| log_group_arn | The ARN of the CloudWatch log group used by the task |
| log_stream_prefix | The awslogs stream prefix for the primary container |

### CloudWatch Alarms

| Name | Description |
|------|-------------|
| cloudwatch_alarm_arns | Map of alarm ARNs keyed by `cpu_utilization`, `memory_utilization`, `running_tasks`, and, when a load balancer is attached, `<target_group>_unhealthy_hosts`, `<target_group>_target_5xx`, `<target_group>_target_response_time` per ALB target group (`production`, plus `alternate` when traffic-shift infrastructure exists) or `nlb_<listener>_unhealthy_hosts` (NLB). Empty when disabled |

## Architecture

### Overview

```
┌──────────────────────────────────────────────────────────────────────────────┐
│                              ECS Service                                      │
├──────────────────────────────────────────────────────────────────────────────┤
│                                                                               │
│  ┌────────────────────────────────────────────────────────────────────────┐  │
│  │                        Task Definition                                  │  │
│  │  • Container definitions (placeholder)   • CPU/Memory allocation       │  │
│  │  • Execution role                        • Task role                   │  │
│  │  • Network mode (awsvpc)                 • Volumes (EFS/Docker)        │  │
│  └────────────────────────────────────────────────────────────────────────┘  │
│                                     │                                         │
│                                     ▼                                         │
│  ┌────────────────────────────────────────────────────────────────────────┐  │
│  │                          ECS Service                                    │  │
│  │  • Rolling or Blue/Green deployment     • Capacity provider strategy   │  │
│  │  • Network configuration                • Circuit breaker              │  │
│  │  • ECS Exec support                     • Tag propagation              │  │
│  └────────────────────────────────────────────────────────────────────────┘  │
│                                                                               │
│  ┌──────────────────────┐  ┌──────────────────────┐  ┌────────────────────┐  │
│  │   Security Group     │  │   Target Groups      │  │  Service Discovery │  │
│  │  • VPC CIDR ingress  │  │  • Rolling: 1 TG     │  │  • Cloud Map       │  │
│  │  • Custom CIDRs      │  │  • Blue/Green: 2 TGs │  │  • DNS A/SRV       │  │
│  │  • All egress        │  │  • Health checks     │  │  • Custom health   │  │
│  └──────────────────────┘  └──────────────────────┘  └────────────────────┘  │
│                                                                               │
│  ┌──────────────────────┐  ┌──────────────────────┐  ┌────────────────────┐  │
│  │   Listener Rules     │  │   Auto Scaling       │  │   IAM Roles        │  │
│  │  • ALB path/host     │  │  • Target tracking   │  │  • Execution role  │  │
│  │  • HTTP headers      │  │  • Scheduled actions │  │  • Task role       │  │
│  │  • NLB listener      │  │  • Custom metrics    │  │  • ECS Exec policy │  │
│  └──────────────────────┘  └──────────────────────┘  └────────────────────┘  │
│                                                                               │
└──────────────────────────────────────────────────────────────────────────────┘
```

### Detailed Module Diagram

```
┌─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│                                    COMPUTE/ECS_SERVICE TERRAFORM MODULE                                              │
└─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘

╔═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╗
║                                                 INPUT VARIABLES                                                        ║
╠═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╣
║                                                                                                                        ║
║  ┌─────────────────────────────┐   ┌─────────────────────────────────┐   ┌─────────────────────────────────────────┐  ║
║  │       GENERAL               │   │         NETWORK                 │   │          ECS CLUSTER                    │  ║
║  ├─────────────────────────────┤   ├─────────────────────────────────┤   ├─────────────────────────────────────────┤  ║
║  │ • name (required)           │   │ • vpc_id (required)             │   │ • cluster_arn (required)                │  ║
║  │ • tags                      │   │ • subnet_ids (required)         │   └─────────────────────────────────────────┘  ║
║  └──────────────┬──────────────┘   │ • public_ip_assignment_enabled  │                                                 ║
║                 │                  │ • security_group_ids            │                                                 ║
║                 │                  │ • allowed_cidr_blocks           │                                                 ║
║                 │                  └─────────────────────────────────┘                                                 ║
║                 ▼                                                                                                      ║
║  ┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐  ║
║  │                                               LOCALS                                                              │  ║
║  │  ┌───────────────────────────────────────────────────────────────────────────────────────────────────────────┐   │  ║
║  │  │ • default_tags = { ManagedBy = "terraform", Module = "compute/ecs_service" }                              │   │  ║
║  │  │ • tags = merge(default_tags, var.tags)                                                                    │   │  ║
║  │  │ • deployment_controller_type = "ECS" (always; strategy is per-deployment)                                 │   │  ║
║  │  │ • placeholder_container_name = "app"                                                                      │   │  ║
║  │  │                                                                                                            │   │  ║
║  │  │ FEATURE FLAGS:                                                                                             │   │  ║
║  │  │ • enable_load_balancer = var.load_balancer_attachment != null && var.load_balancer_attachment.enabled     │   │  ║
║  │  │ • enable_nlb_listener = enable_load_balancer && nlb_listeners is configured                                │   │  ║
║  │  │ • auto_scaling_enabled = var.auto_scaling != null && var.auto_scaling.enabled                              │   │  ║
║  │  │ • enable_service_discovery = var.service_discovery != null                                                │   │  ║
║  │  │ • create_execution_role = var.execution_role_arn == null                                                  │   │  ║
║  │  │ • create_task_role = var.task_role_arn == null                                                            │   │  ║
║  │  └───────────────────────────────────────────────────────────────────────────────────────────────────────────┘   │  ║
║  └──────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘  ║
║                                                                                                                        ║
║  ┌─────────────────────────────┐   ┌─────────────────────────────────┐   ┌─────────────────────────────────────────┐  ║
║  │   TASK DEFINITION           │   │       SERVICE CONFIG            │   │        DEPLOYMENT                       │  ║
║  ├─────────────────────────────┤   ├─────────────────────────────────┤   ├─────────────────────────────────────────┤  ║
║  │ • task_cpu                  │   │ • desired_count                 │   │ • deployment_type (strategy seed)       │  ║
║  │ • task_memory               │   │ • execute_command_enabled        │   │ • deployment_minimum_healthy_percent    │  ║
║  │ • container_port            │   │ • new_deployment_forcing_enabled│   │ • deployment_maximum_percent            │  ║
║  │ • launch_type               │   │ • steady_state_wait_enabled     │   │ • deployment_circuit_breaker            │  ║
║  │ • network_mode              │   │ • platform_version              │   └─────────────────────────────────────────┘  ║
║  │ • requires_compatibilities  │   │ • capacity_provider_strategies  │                                                ║
║  │ • runtime_platform          │   │ • health_check_grace_period_    │                                                ║
║  │ • volumes[]                 │   │   seconds                       │                                                ║
║  └─────────────────────────────┘   └─────────────────────────────────┘                                                ║
║                                                                                                                        ║
║  ┌─────────────────────────────┐   ┌─────────────────────────────────┐                                                ║
║  │          IAM                │   │       SECURITY                  │                                                ║
║  ├─────────────────────────────┤   ├─────────────────────────────────┤                                                ║
║  │ • execution_role_arn        │   │ • security_group_ids            │                                                ║
║  │ • task_role_arn             │   │ • allowed_cidr_blocks           │                                                ║
║  │ • execution_role_policies[] │   └─────────────────────────────────┘                                                ║
║  │ • task_role_policies[]      │                                                                                      ║
║  └─────────────────────────────┘                                                                                      ║
║                                                                                                                        ║
║  ┌──────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐  ║
║  │                                      LOAD BALANCER ATTACHMENT                                                     │  ║
║  ├──────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤  ║
║  │ • load_balancer_attachment:                                                                                      │  ║
║  │   - enabled                     │ - target_group: port, protocol, target_type, deregistration_delay,             │  ║
║  │   - container_name/port         │               health_check{}, stickiness{}                                     │  ║
║  │   - listener_rules[]: listener_arn, priority (optional), conditions[], weight                                     │  ║
║  │   - nlb_listener or nlb_listeners[]: NLB, listener, container port, target protocol, and TLS settings            │  ║
║  └──────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘  ║
║                                                                                                                        ║
║  ┌─────────────────────────────┐   ┌─────────────────────────────────┐                                                ║
║  │     AUTO SCALING            │   │     SERVICE DISCOVERY           │                                                ║
║  ├─────────────────────────────┤   ├─────────────────────────────────┤                                                ║
║  │ • auto_scaling:             │   │ • service_discovery:            │                                                ║
║  │   - enabled                 │   │   - namespace_id                │                                                ║
║  │   - min_capacity            │   │   - dns_record_type (A/SRV)     │                                                ║
║  │   - max_capacity            │   │   - dns_ttl                     │                                                ║
║  │   - target_tracking[]:      │   │   - routing_policy              │                                                ║
║  │     · policy_name           │   │   - health_check_custom_config  │                                                ║
║  │     · target_value          │   └─────────────────────────────────┘                                                ║
║  │     · predefined_metric     │                                                                                      ║
║  │     · custom_metric{}       │                                                                                      ║
║  │     · scale_in/out_cooldown │                                                                                      ║
║  │     · scale_in_enabled      │                                                                                      ║
║  │   - scheduled[]:            │                                                                                      ║
║  │     · name, schedule (cron) │                                                                                      ║
║  │     · min/max_capacity      │                                                                                      ║
║  │     · timezone, start/end   │                                                                                      ║
║  └─────────────────────────────┘                                                                                      ║
╚═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╝
                                                         │
                                                         ▼
╔═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╗
║                                              TERRAFORM RESOURCES                                                       ║
╠═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╣
║                                                                                                                        ║
║    ┌─────────────────────────────────────────────────────────────────────────────────────────────────────────────┐    ║
║    │                                    IAM ROLES & POLICIES                                                      │    ║
║    │                       (conditional: create_execution_role / create_task_role)                                │    ║
║    ├─────────────────────────────────────────────────────────────────────────────────────────────────────────────┤    ║
║    │  aws_iam_role.execution[0]              │  aws_iam_role.task[0]                                             │    ║
║    │  aws_iam_role_policy_attachment         │  aws_iam_role_policy.task_exec_command[0]                         │    ║
║    │    .execution_base[0]                   │  aws_iam_role_policy_attachment.task_additional                   │    ║
║    │  aws_iam_role_policy.execution_secrets  │                                                                    │    ║
║    │  aws_iam_role_policy_attachment         │                                                                    │    ║
║    │    .execution_additional                │                                                                    │    ║
║    └──────────────────────────────────────────────────────────────────────┬──────────────────────────────────────┘    ║
║                                                                           │                                            ║
║                                                                           ▼                                            ║
║    ┌─────────────────────────────────────────────────────────────────────────────────────────────────────────────┐    ║
║    │                                    aws_ecs_task_definition.this                                             │    ║
║    ├─────────────────────────────────────────────────────────────────────────────────────────────────────────────┤    ║
║    │ Configures: family, CPU, memory, network mode, container definitions (placeholder),                         │    ║
║    │             execution_role_arn, task_role_arn, runtime_platform, volumes (EFS/Docker)                       │    ║
║    │ Lifecycle: ignore_changes = all (external deployment controller manages updates)                            │    ║
║    └──────────────────────────────────────────────────────────────────────┬──────────────────────────────────────┘    ║
║                                                                           │                                            ║
║                   ┌───────────────────────────────────────────────────────┼───────────────────────────────────┐        ║
║                   │                                                       │                                   │        ║
║                   ▼                                                       ▼                                   ▼        ║
║    ┌──────────────────────────────┐    ┌──────────────────────────────────────────────────────────────────────────┐   ║
║    │  module.security_group       │    │                         aws_ecs_service.this                             │   ║
║    │  (networking/security-groups)│    │                             (CORE RESOURCE)                              │   ║
║    ├──────────────────────────────┤    ├──────────────────────────────────────────────────────────────────────────┤   ║
║    │ • VPC CIDR ingress on        │    │  ┌──────────────────┐  ┌───────────────────┐  ┌───────────────────────┐  │   ║
║    │   container port             │    │  │network_configuration│ │ load_balancer     │  │ service_registries   │  │   ║
║    │ • Custom CIDR ingress        │    │  │   (dynamic)      │  │    (dynamic)      │  │     (dynamic)        │  │   ║
║    │ • All egress                 │    │  └──────────────────┘  └───────────────────┘  └───────────────────────┘  │   ║
║    └──────────────────────────────┘    │                                                                          │   ║
║                                        │  ┌──────────────────┐  ┌───────────────────┐                             │   ║
║                                        │  │deployment_circuit │  │capacity_provider_ │                             │   ║
║                                        │  │  _breaker(dynamic)│  │ strategy (dynamic)│                             │   ║
║                                        │  └──────────────────┘  └───────────────────┘                             │   ║
║                                        │                                                                          │   ║
║                                        │  deployment_controller.type = ECS (always)                               │   ║
║                                        └────────────────────────────────────┬─────────────────────────────────────┘   ║
║                                                                             │                                          ║
║           ┌─────────────────────────────────────────┬───────────────────────┼───────────────────────┬───────────────┐  ║
║           │                                         │                       │                       │               │  ║
║           ▼                                         ▼                       ▼                       ▼               ▼  ║
║    ┌───────────────────────┐    ┌───────────────────────────────┐    ┌──────────────────┐   ┌────────────────────────┐ ║
║    │  TARGET GROUPS        │    │  aws_lb_listener_rule.alb     │    │ aws_lb_listener  │   │aws_service_discovery   │ ║
║    │  (conditional)        │    │  (for_each: listener_rules)   │    │   .nlb[0]        │   │  _service.this[0]      │ ║
║    ├───────────────────────┤    ├───────────────────────────────┤    │  (count: 0 or 1) │   │(count: 0 or 1)         │ ║
║    │ Always (when LB):     │    │ • path-pattern condition      │    ├──────────────────┤   ├────────────────────────┤ ║
║    │  aws_lb_target_group  │    │ • host-header condition       │    │ • TCP/TLS/UDP    │   │ • Cloud Map DNS        │ ║
║    │   .tg_1[0] (prod)     │    │ • http-header condition       │    │ • Certificate    │   │ • A or SRV records     │ ║
║    │  aws_lb_target_group  │    │ • query-string condition      │    │ • SSL policy     │   │ • Custom health check  │ ║
║    │   .tg_2[0] (alt)      │    │ • source-ip condition         │    └──────────────────┘   └────────────────────────┘ ║
║    │                       │    │ lifecycle: ignore action      │                                                      ║
║    │                       │    │  (ECS controller rewrites)    │                                                      ║
║    │                       │    └───────────────────────────────┘                                                      ║
║    │                       │                                                                                           ║
║    └───────────────────────┘                                                                                           ║
║                                                                                                                        ║
║                   ┌─────────────────────────────────────────────────────────────────────────────────────┐              ║
║                   │                              AUTO SCALING RESOURCES                                  │              ║
║                   │                         (conditional: auto_scaling_enabled)                           │              ║
║                   ├─────────────────────────────────────────────────────────────────────────────────────┤              ║
║                   │                                                                                      │              ║
║                   │  aws_appautoscaling_target.this[0]                                                   │              ║
║                   │        │                                                                             │              ║
║                   │        ├──────────────────────────────────────────────────┐                          │              ║
║                   │        │                                                  │                          │              ║
║                   │        ▼                                                  ▼                          │              ║
║                   │  aws_appautoscaling_policy.target_tracking         aws_appautoscaling_scheduled      │              ║
║                   │        (for_each)                                   _action.this (for_each)          │              ║
║                   │  • ECSServiceAverageCPUUtilization                • Cron-based scheduling            │              ║
║                   │  • ECSServiceAverageMemoryUtilization             • Time zone support                │              ║
║                   │  • ALBRequestCountPerTarget                       • Min/max capacity adjustment      │              ║
║                   │  • Custom CloudWatch metrics                                                         │              ║
║                   └─────────────────────────────────────────────────────────────────────────────────────┘              ║
║                                                                                                                        ║
╚═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╝
                                                         │
                                                         ▼
╔═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╗
║                                                   OUTPUTS                                                              ║
╠═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╣
║                                                                                                                        ║
║  ┌─────────────────────────────────────────┐   ┌─────────────────────────────────────────┐                            ║
║  │           ECS SERVICE                   │   │          TASK DEFINITION                │                            ║
║  ├─────────────────────────────────────────┤   ├─────────────────────────────────────────┤                            ║
║  │ • service_id                            │   │ • task_definition_arn                   │                            ║
║  │ • service_arn                           │   │ • task_definition_family                │                            ║
║  │ • service_name                          │   │ • task_definition_revision              │                            ║
║  │ • service_cluster                       │   └─────────────────────────────────────────┘                            ║
║  └─────────────────────────────────────────┘                                                                          ║
║                                                                                                                        ║
║  ┌─────────────────────────────────────────┐   ┌─────────────────────────────────────────┐                            ║
║  │            IAM ROLES                    │   │          SECURITY GROUP                 │                            ║
║  ├─────────────────────────────────────────┤   ├─────────────────────────────────────────┤                            ║
║  │ • execution_role_arn                    │   │ • security_group_id                     │                            ║
║  │ • execution_role_name                   │   │ • security_group_arn                    │                            ║
║  │ • task_role_arn                         │   └─────────────────────────────────────────┘                            ║
║  │ • task_role_name                        │                                                                          ║
║  └─────────────────────────────────────────┘                                                                          ║
║                                                                                                                        ║
║  ┌─────────────────────────────────────────┐   ┌─────────────────────────────────────────┐                            ║
║  │      TARGET GROUPS (always w/ LB)       │   │    TRAFFIC-SHIFT INFRA                  │                            ║
║  ├─────────────────────────────────────────┤   ├─────────────────────────────────────────┤                            ║
║  │ • production_target_group_arn           │   │ • alternate_target_group_arn            │                            ║
║  │ • production_target_group_name          │   │ • alternate_target_group_name           │                            ║
║  │ • target_group_arn (alias)              │   │ • ecs_infrastructure_role_arn           │                            ║
║  └─────────────────────────────────────────┘   │ • target_group_arns (map)               │                            ║
║                                                │                                         │                            ║
║                                                └─────────────────────────────────────────┘                            ║
║                                                                                                                        ║
║  ┌─────────────────────────────────────────┐   ┌─────────────────────────────────────────┐                            ║
║  │          AUTO SCALING                   │   │        SERVICE DISCOVERY                │                            ║
║  ├─────────────────────────────────────────┤   ├─────────────────────────────────────────┤                            ║
║  │ • autoscaling_target_arn                │   │ • service_discovery_arn                 │                            ║
║  │ • autoscaling_policies (map)            │   │ • service_discovery_id                  │                            ║
║  └─────────────────────────────────────────┘   └─────────────────────────────────────────┘                            ║
║                                                                                                                        ║
║  ┌─────────────────────────────────────────┐   ┌─────────────────────────────────────────┐                            ║
║  │         CONTAINER INFO                  │   │         NLB LISTENER                    │                            ║
║  ├─────────────────────────────────────────┤   ├─────────────────────────────────────────┤                            ║
║  │ • container_name                        │   │ • nlb_listener_arn                      │                            ║
║  │ • container_port                        │   └─────────────────────────────────────────┘                            ║
║  └─────────────────────────────────────────┘                                                                          ║
╚═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╝
```

### Data Flow Diagram

```
╔═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╗
║                                              DATA FLOW DIAGRAM                                                         ║
╠═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╣
║                                                                                                                        ║
║                              ┌────────────────────────────────────────────┐                                            ║
║                              │    var.execution_role_arn (null = create)  │                                            ║
║                              │    var.task_role_arn (null = create)       │                                            ║
║                              └───────────────────┬────────────────────────┘                                            ║
║                                                  │                                                                     ║
║                                                  ▼                                                                     ║
║  var.execution_role_policies ───► aws_iam_role.execution[0] ◄─── var.execute_command_enabled                           ║
║  var.task_role_policies ────────► aws_iam_role.task[0] ◄──────── var.execute_command_enabled                           ║
║                                                  │                                                                     ║
║                                                  ▼                                                                     ║
║  var.task_cpu ─────────────────────────────────────────────────────────────┐                                           ║
║  var.task_memory ──────────────────────────────────────────────────────────┤                                           ║
║  var.container_port ───────────────────────────────────────────────────────┤                                           ║
║  var.network_mode ─────────────────────────────────────────────────────────┤                                           ║
║  var.runtime_platform ─────────────────────────────────────────────────────┤                                           ║
║  var.volumes ──────────────────────────────────────────────────────────────┤                                           ║
║                                                                            ▼                                           ║
║                                              ┌───────────────────────────────────────┐                                 ║
║                                              │    aws_ecs_task_definition.this       │                                 ║
║                                              └───────────────────┬───────────────────┘                                 ║
║                                                                  │                                                     ║
║  var.vpc_id ───────────────────────────────────────────────────────────────────────────────────────────┐               ║
║  var.subnet_ids ───────────────────────────────────────────────────────────────────────────────────────┤               ║
║  var.public_ip_assignment_enabled ─────────────────────────────────────────────────────────────────────┤               ║
║  var.allowed_cidr_blocks ──────────► module.security_group ────────────────────────────────────────────┤               ║
║  var.security_group_ids ───────────────────────────────────────────────────────────────────────────────┤               ║
║                                                                                                        │               ║
║  var.cluster_arn ──────────────────────────────────────────────────────────────────────────────────────┤               ║
║  var.desired_count ────────────────────────────────────────────────────────────────────────────────────┤               ║
║  var.deployment_type ──────────────────────────────────────────────────────────────────────────────────┤               ║
║  var.deployment_circuit_breaker ───────────────────────────────────────────────────────────────────────┤               ║
║  var.capacity_provider_strategies ─────────────────────────────────────────────────────────────────────┤               ║
║                                                                                                        ▼               ║
║                              ┌───────────────────────────────────────────────────────────────────────────┐             ║
║                              │                        aws_ecs_service.this                               │             ║
║                              └────────────────────────────────────┬──────────────────────────────────────┘             ║
║                                                                   │                                                    ║
║           ┌─────────────────────┬─────────────────────┬───────────┴────────┬──────────────────┬──────────────────┐     ║
║           │                     │                     │                    │                  │                  │     ║
║           ▼                     ▼                     ▼                    ▼                  ▼                  ▼     ║
║  var.load_balancer_     var.load_balancer_    var.load_balancer_   var.auto_scaling   var.service_   (ECS Tasks)     ║
║    attachment           attachment            attachment                               discovery                      ║
║    .target_group        .listener_rules       .nlb_listeners                                                          ║
║           │                     │                     │                    │                  │                       ║
║           ▼                     ▼                     ▼                    ▼                  ▼                       ║
║  aws_lb_target_group    aws_lb_listener_rule  aws_lb_listener     aws_appautoscaling_  aws_service_discovery_        ║
║  .tg_1/.tg_2 + extras    .alb (for_each)       .nlb + extras       target.this[0]       service.this[0]               ║
║                                                                          │                                            ║
║                                                                          │                                            ║
║                              ┌───────────────────────────────────────────┴───────────────────────────┐                 ║
║                              │                                                                       │                 ║
║                              ▼                                                                       ▼                 ║
║  var.auto_scaling.target_tracking ──► aws_appautoscaling_policy.target_tracking                     │                 ║
║  var.auto_scaling.scheduled ────────► aws_appautoscaling_scheduled_action.this                      │                 ║
║                                                                                                      │                 ║
║                                                                                                      ▼                 ║
║                                                                                               MODULE OUTPUTS           ║
╚═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╝
```

### Resource Summary

| Resource | Count Logic | Purpose |
|----------|-------------|---------|
| `aws_iam_role.execution` | 0 or 1 | Task execution role (pulls images, writes logs) |
| `aws_iam_role.task` | 0 or 1 | Task role (application permissions) |
| `aws_iam_role_policy_attachment` | varies | Policy attachments for roles |
| `aws_ecs_task_definition` | 1 | Container configuration (placeholder) |
| `aws_ecs_service` | 1 | Core ECS service resource |
| `module.security_group` | 1 | Security group for tasks |
| `aws_lb_target_group.tg_1` | 0 or 1 | Production target group (created whenever a load balancer is attached) |
| `aws_lb_target_group.tg_2` | 0 or 1 | Alternate target group ECS shifts traffic to during native deployments |
| `aws_iam_role.ecs_infrastructure` | 0 or 1 | Role ECS assumes for load-balancer wiring during traffic shifts |
| `aws_lb_listener_rule.alb` | for_each | ALB listener rules |
| `aws_lb_listener.nlb` | 0 or 1 | NLB listener |
| `aws_service_discovery_service` | 0 or 1 | Cloud Map service |
| `aws_appautoscaling_target` | 0 or 1 | Auto scaling target |
| `aws_appautoscaling_policy.target_tracking` | for_each | Target tracking policies |
| `aws_appautoscaling_scheduled_action` | for_each | Scheduled scaling actions |

## FAQ

### What is the placeholder container and why is it used?

The module deploys `public.ecr.aws/docker/library/hello-world:latest` as a placeholder container. This enables an **infrastructure-first provisioning workflow**:

1. **Provision Infrastructure**: Terraform creates the ECS service, target groups, auto scaling, etc.
2. **Configure External Deployment Controller**: Use module outputs to set up the external deployment controller (e.g. CodeDeploy application and deployment group)
3. **Deploy Application**: The external controller updates the task definition with your actual application

The placeholder container prints a message and exits, so load balancer health checks will fail until the actual application is deployed. This is expected behavior.

### When should I use which deployment strategy?

All four strategies run on the native ECS deployment controller — no
CodeDeploy and no external controller.

The same infrastructure (2 target groups + infrastructure role) backs every load-balanced service, so eligible services can switch strategy on their next deployment. ALB traffic-shift deployments require a single production listener rule.

| Feature | Rolling | Blue/Green | Linear | Canary |
|---------|---------|------------|--------|--------|
| **Traffic shift** | Task replacement (min/max healthy %) | All-at-once + bake | Equal % steps + per-step bake | Small % first, then the rest |
| **Rollback** | Circuit breaker | Instant (old revision kept through bake) | Instant | Instant |
| **Testing** | None | Test-listener validation before shift | Per-step validation | Canary validation |
| **Target groups used** | Production only | Both | Both | Both |

**Use rolling when:** simple deployments with automatic rollback are sufficient.

**Use blue/green when:** you want full validation of the new revision (optionally via a test listener rule) before shifting all production traffic at once, with instant rollback during the bake window.

**Use linear/canary when:** you want production traffic to shift gradually with monitoring between steps.

### How do I access the standby service during a traffic-shift deployment?

For ALB-backed blue_green, linear, and canary deployments, the module creates a test listener rule that routes matching requests to the standby, or green, task set on the alternate target group. The request must match the same host/path conditions as the production listener rule and include the test selector.

By default, the selector is the query parameter `__x-rvn-test__=1`:

```bash
curl "https://api.example.com/health?__x-rvn-test__=1"
```

The alternate target group only has registered targets while ECS is running a traffic-shift deployment. Outside that window, the standby route may have no healthy targets.

To override the query parameter in Terraform:

```hcl
test_query_string_key   = "preview"
test_query_string_value = "green"
```

Then request `?preview=green`.

To use an HTTP header instead of a query parameter:

```hcl
test_traffic_condition_type = "header"
test_header_name            = "X-Ravion-Test"
test_header_value           = "1"
```

Then send the header with the request:

```bash
curl -H "X-Ravion-Test: 1" "https://api.example.com/health"
```

When using the Ravion ECS Web Server module definition, set the same lower-level variables through Advanced Terraform variables. For example, to use a header selector:

```json
{
  "test_traffic_condition_type": "header",
  "test_header_name": "X-Ravion-Test",
  "test_header_value": "1"
}
```

The ALB rule can use one selector type per service: either `query-string` or `header`.

### How do I use this module with an NLB instead of an ALB?

For one or more NLB listeners, configure `nlb_listeners` instead of `listener_rules`:

```hcl
load_balancer_attachment = {
  target_group = {
    port     = 5000
    protocol = "TCP"  # or "TLS", "UDP", "TCP_UDP"
  }
  # No listener_rules for NLB
  nlb_listeners = [{
    nlb_arn         = aws_lb.nlb.arn
    port            = 5000
    protocol        = "TCP"
    container_port  = 5000
    target_protocol = "TCP"
    # For TLS:
    # certificate_arn = "arn:aws:acm:..."
    # ssl_policy      = "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"
  }]
}
```

NLB listeners support rolling deployments only. To expose multiple ports, add more items:

```hcl
deployment_type = "rolling"

load_balancer_attachment = {
  target_group = {
    port     = 5000
    protocol = "TCP"
  }
  nlb_listeners = [
    {
      nlb_arn         = aws_lb.nlb.arn
      port            = 5000
      protocol        = "TCP"
      container_port  = 5000
      target_protocol = "TCP"
    },
    {
      nlb_arn         = aws_lb.nlb.arn
      port            = 5443
      protocol        = "TLS"
      container_port  = 5443
      target_protocol = "TLS"
      certificate_arn = aws_acm_certificate.service.arn
    },
  ]
}
```

### Can I use both ALB listener rules and NLB listeners?

No, each ECS service can only be attached to one load balancer. Use either:
- `listener_rules` for ALB (path/host-based routing)
- `nlb_listeners` for NLB (TCP/TLS/UDP)

### How does auto scaling work with the predefined metrics?

The module supports these predefined ECS metrics:

| Metric | Description |
|--------|-------------|
| `ECSServiceAverageCPUUtilization` | Average CPU utilization across all tasks |
| `ECSServiceAverageMemoryUtilization` | Average memory utilization across all tasks |
| `ALBRequestCountPerTarget` | Average request count per target (requires load balancer) |

Example with multiple target tracking policies:

```hcl
auto_scaling = {
  min_capacity = 2
  max_capacity = 100

  target_tracking = [
    {
      policy_name       = "cpu-utilization"
      target_value      = 70
      predefined_metric = "ECSServiceAverageCPUUtilization"
    },
    {
      policy_name       = "request-count"
      target_value      = 1000
      predefined_metric = "ALBRequestCountPerTarget"
    }
  ]
}
```

### How do I attach EFS volumes to my tasks?

Configure the `volumes` variable with EFS configuration:

```hcl
volumes = [
  {
    name = "my-efs-volume"
    efs_volume_configuration = {
      file_system_id     = "fs-12345678"
      root_directory     = "/app-data"
      transit_encryption = "ENABLED"
      authorization_config = {
        access_point_id = "fsap-12345678"
        iam             = "ENABLED"
      }
    }
  }
]
```

Note: The placeholder task definition does not mount volumes. Your application task definition (deployed by the external controller) should include the volume mounts.

### How do I enable ECS Exec for debugging?

Set `execute_command_enabled = true`. This will:

1. Add necessary IAM permissions to the task role
2. Enable execute command on the ECS service

Then use the AWS CLI to connect:

```bash
aws ecs execute-command \
  --cluster my-cluster \
  --task <task-id> \
  --container app \
  --interactive \
  --command "/bin/sh"
```

### What listener rule conditions are supported?

The module supports all ALB listener rule conditions:

| Condition Type | Description | Example |
|---------------|-------------|---------|
| `path-pattern` | URL path pattern | `["/api/*", "/v1/*"]` |
| `host-header` | Host header values | `["api.example.com"]` |
| `http-header` | HTTP header name and values | `["X-Custom-Header", "value1", "value2"]` |
| `http-request-method` | HTTP methods | `["GET", "POST"]` |
| `query-string` | Query string parameters | `["key", "value"]` |
| `source-ip` | Source IP CIDR blocks | `["10.0.0.0/8"]` |

### How do I use capacity providers instead of launch type?

Use `capacity_provider_strategies` instead of relying on `launch_type`:

```hcl
capacity_provider_strategies = [
  {
    capacity_provider = "FARGATE"
    weight            = 1
    base              = 2  # Always keep 2 tasks on Fargate
  },
  {
    capacity_provider = "FARGATE_SPOT"
    weight            = 4  # 4:1 ratio of Spot to On-Demand
  }
]
```

When `capacity_provider_strategies` is set, `launch_type` is ignored.

## Deployment Workflow

This module is designed for an infrastructure-first provisioning workflow:

1. **Provision Infrastructure**: This module creates the ECS service with a placeholder container
2. **Configure External Deployment Controller**: Use the module outputs to set up your external deployment controller (e.g. CodeDeploy application and deployment group)
3. **Deploy Application**: The external controller updates the task definition with the actual application container

### Placeholder Container

The module deploys the hello-world container (`public.ecr.aws/docker/library/hello-world:latest`) as a placeholder. This container prints a message and exits, so:
- Load balancer health checks will fail until the actual application is deployed
- This is expected behavior for infrastructure-first provisioning
- The external deployment controller should deploy the actual application immediately after infrastructure is ready

## Deployment Strategies

### Rolling Deployment (Default)

Uses the ECS deployment controller for zero-downtime rolling updates:
- Configurable minimum/maximum healthy percent
- Built-in circuit breaker with optional rollback
- Simple and fully managed by ECS

### Rolling Deployment Success

Ravion always enables ECS early success for rolling application deployments. By default,
the deployment succeeds when 100% of the desired new tasks are running and healthy,
then old tasks drain in the background (`DEFERRED`). Alarm bake time still applies.

The ECS web, worker, and NLB module definitions expose **Healthy tasks required for
success (%)** and **Wait for old tasks to drain**. Enable the latter (`BLOCKING`) to wait for source tasks to
drain. A lower healthy percentage lets remaining target tasks scale after success.
The success percentage must be at least **Minimum healthy percent**, the availability
floor across old and new revisions. Lower that floor explicitly before selecting a
lower success threshold. A 0% threshold still requires at least one healthy new task
for a nonzero service.

ECS deployment rollback monitoring ends at success. Source tasks may remain protected
or draining afterward; their presence does not hold up subsequent deployments.

Tower applies these settings through `UpdateService`; Terraform ignores changes to
`deployment_configuration`. The AWS provider currently does not expose early-success
fields, so initial Terraform service creation uses its normal completion behavior;
the first Ravion application deployment applies the selected policy. Existing module
instances without overrides use 100% / DEFERRED with the updated Tower workflow.

### Native Traffic-Shift Strategies (blue_green / linear / canary)

The infrastructure for the ECS deployment controller's built-in traffic shifting is provisioned for **every** load-balanced service — not just those created with a native `deployment_type` — so the strategy can change between deployments without Terraform changes:
- Two target groups (tg-1 = production, tg-2 = alternate); rolling deployments only ever use tg-1
- An ECS infrastructure IAM role (AmazonECSInfrastructureRolePolicyForLoadBalancers) that ECS assumes to rewrite listener rules and (de)register targets during the shift
- The service's `load_balancer.advanced_configuration` (alternate target group, production listener rule, optional test listener rule, infrastructure role)
- `deployment_configuration` is seeded from `deployment_type` / `deployment_strategy_config` at create time only; the Flightcontrol deploy manager passes the authoritative configuration — including pause lifecycle hooks — on every UpdateService call, so the block is in `ignore_changes`

### ALB group stickiness

When the target groups have target-level stickiness, ELBv2 requires group stickiness on any multi-target-group forward that references them, so the module turns it on for the production and test listener rules. Group stickiness sets the `AWSALBTG` cookie, which sends a returning client to the target group it reached last.

ECS cutovers only change the rule's target-group weights, and the weights apply only to requests without an `AWSALBTG` cookie. AWS counts the duration from the client's last request, so a client that sends requests more often than the duration (for example, polling every 30 seconds) stays on the old target group for the whole deploy. When ECS removes the old tasks after the bake, the ALB returns 503s to those clients.

`alb_group_stickiness_duration` therefore defaults to 1 second, the ELBv2 minimum, which satisfies ELBv2 without pinning clients across a deploy. Raising it keeps clients on the deployment they first reached during the shift, at the cost of 503s for those still active when the old tasks are removed. With a traffic-shift strategy the module rejects values above `max(1, bake_time_in_minutes × 60)`; AWS recommends 5 minutes or less ([Blue/green deployments with Application Load Balancer](https://aws.amazon.com/blogs/devops/blue-green-deployments-with-application-load-balancer/)).

The listener rules have `ignore_changes = [action]`, so Terraform only sets the duration when it creates a rule. The `listener_rule_group_stickiness_duration` output carries the desired value, and the Ravion deploy manager applies it to the existing production and test rules before each deploy, keeping their target groups and weights.

## Notes

- The module creates a security group that allows inbound traffic from the VPC CIDR on the container port
- For Fargate tasks in public subnets without NAT, set `public_ip_assignment_enabled = true`
- The placeholder container uses hello-world from public ECR - no special permissions needed
- For blue_green/linear/canary deployments, ECS itself executes the traffic shift; the Flightcontrol deploy manager drives it via UpdateService and pause lifecycle hooks
- The task definition has `lifecycle { ignore_changes = all }` since the external deployment controller manages updates
- Listener rules have `lifecycle { ignore_changes = [action] }` — the ECS deployment controller rewrites the forward action (weighted target groups) during native traffic shifts
- When using `ALBRequestCountPerTarget` metric for auto scaling, a load balancer must be configured
- The `desired_count` defaults to 0 for infrastructure-first provisioning; the external controller will manage the actual count
- Target group names are truncated to meet AWS naming requirements (max 32 characters)
