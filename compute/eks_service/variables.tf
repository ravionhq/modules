################################################################################
# General
################################################################################

variable "name" {
  type        = string
  description = "Name for the target group, listener rule, and related resources. Underscores are replaced with hyphens in the target group name, which ELBv2 restricts to alphanumerics and hyphens."

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9_-]{0,254}$", var.name))
    error_message = "The name must be 1-255 characters: start with alphanumeric, then alphanumerics, hyphens, or underscores."
  }
}

variable "target_group_name" {
  type        = string
  description = "Explicit target group name. When null, the name is derived from var.name. Set it when another workload in the VPC already owns the derived name, since ELBv2 target group names are unique per region."
  default     = null

  validation {
    condition     = var.target_group_name == null || can(regex("^[A-Za-z0-9][A-Za-z0-9-]{0,30}[A-Za-z0-9]$", var.target_group_name)) || can(regex("^[A-Za-z0-9]$", var.target_group_name))
    error_message = "The target_group_name must be 1-32 alphanumerics or hyphens, and cannot start or end with a hyphen."
  }
}

variable "region" {
  type        = string
  description = "AWS region. When null, the provider's configured region is used."
  default     = null
}

variable "tags" {
  type        = map(string)
  description = "A map of tags to assign to all resources."
  default     = {}
}

################################################################################
# Network
################################################################################

variable "vpc_id" {
  type        = string
  description = "ID of the VPC the EKS cluster runs in. The target group must live in the same VPC as the pods it registers."

  validation {
    condition     = can(regex("^vpc-", var.vpc_id))
    error_message = "The vpc_id must be a valid VPC ID starting with 'vpc-'."
  }
}

################################################################################
# Fargate
################################################################################

variable "fargate_profile" {
  type = object({
    name       = string
    subnet_ids = list(string)
    selectors = list(object({
      namespace = string
      labels    = map(string)
    }))
  })
  description = "Optional EKS Fargate profile for this workload. Set to null to schedule without a workload-managed profile. EKS Fargate is on-demand only and requires private subnets."
  default     = null

  validation {
    condition     = var.fargate_profile == null || try(can(regex("^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$", var.fargate_profile.name)), false)
    error_message = "The fargate_profile.name must be 1-63 alphanumeric, hyphen, or underscore characters and start with an alphanumeric character."
  }

  validation {
    condition     = var.fargate_profile == null || try(length(var.fargate_profile.selectors) >= 1, false)
    error_message = "The fargate_profile must include at least one selector."
  }

  validation {
    condition     = var.fargate_profile == null || var.cluster_name != null
    error_message = "The cluster_name must be set when fargate_profile is configured."
  }
}

################################################################################
# Target Group
################################################################################

variable "container_port" {
  type        = number
  description = "Port the application container listens on. The chart's Service targets this port and the AWS Load Balancer Controller registers pod IPs against it."
  default     = 8080

  validation {
    condition     = var.container_port >= 1 && var.container_port <= 65535
    error_message = "The container_port must be between 1 and 65535."
  }
}

variable "target_group_protocol" {
  type        = string
  description = "Protocol the load balancer uses to reach pods."
  default     = "HTTP"

  validation {
    condition     = contains(["HTTP", "HTTPS"], var.target_group_protocol)
    error_message = "The target_group_protocol must be HTTP or HTTPS."
  }
}

variable "target_group_deregistration_delay" {
  type        = number
  description = "Seconds the load balancer waits before deregistering a target, letting in-flight requests drain."
  default     = 300

  validation {
    condition     = var.target_group_deregistration_delay >= 0 && var.target_group_deregistration_delay <= 3600
    error_message = "The target_group_deregistration_delay must be between 0 and 3600."
  }
}

variable "target_group_slow_start" {
  type        = number
  description = "Seconds over which the load balancer ramps traffic to newly registered targets. Use 0 to disable."
  default     = 0

  validation {
    condition     = var.target_group_slow_start == 0 || (var.target_group_slow_start >= 30 && var.target_group_slow_start <= 900)
    error_message = "The target_group_slow_start must be 0 (disabled) or between 30 and 900."
  }
}

variable "target_group_health_check" {
  type = object({
    enabled             = optional(bool, true)
    path                = optional(string, "/")
    port                = optional(string, "traffic-port")
    protocol            = optional(string, null)
    matcher             = optional(string, "200-399")
    interval            = optional(number, 15)
    timeout             = optional(number, 5)
    healthy_threshold   = optional(number, 2)
    unhealthy_threshold = optional(number, 2)
  })
  description = "Load balancer health check applied to the target group. Independent of the chart's Kubernetes readiness probe: this one decides whether the load balancer sends traffic to a pod."
  default     = {}

  validation {
    condition     = var.target_group_health_check.protocol == null || contains(["HTTP", "HTTPS"], coalesce(var.target_group_health_check.protocol, "HTTP"))
    error_message = "The target_group_health_check.protocol must be HTTP or HTTPS when set."
  }

  validation {
    condition     = var.target_group_health_check.timeout < var.target_group_health_check.interval
    error_message = "The target_group_health_check.timeout must be lower than target_group_health_check.interval."
  }
}

variable "target_group_stickiness" {
  type = object({
    enabled         = optional(bool, false)
    type            = optional(string, "lb_cookie")
    cookie_duration = optional(number, 86400)
    cookie_name     = optional(string, null)
  })
  description = "Target group cookie stickiness, keeping repeat requests on the same pod when possible."
  default     = {}

  validation {
    condition     = contains(["lb_cookie", "app_cookie"], var.target_group_stickiness.type)
    error_message = "The target_group_stickiness.type must be lb_cookie or app_cookie."
  }

  validation {
    condition     = !(var.target_group_stickiness.enabled && var.target_group_stickiness.type == "app_cookie") || try(length(var.target_group_stickiness.cookie_name), 0) > 0
    error_message = "The target_group_stickiness.cookie_name is required when target_group_stickiness.type is app_cookie."
  }
}

################################################################################
# Listener Rule
################################################################################

variable "listener_arn" {
  type        = string
  description = "ARN of the shared load balancer listener the rule is attached to. Comes from the EKS Add-ons module's public or private ALB. When null, no target group, listener rule, or load balancer lookup is created, which is how the worker and cron workloads use this module."
  default     = null

  validation {
    condition     = var.listener_arn == null || can(regex("^arn:aws[a-zA-Z-]*:elasticloadbalancing:", var.listener_arn))
    error_message = "The listener_arn must be an elasticloadbalancing ARN."
  }
}

variable "listener_rule_priority" {
  type        = number
  description = "Listener rule priority. When null, AWS assigns the next available priority."
  default     = null

  validation {
    condition     = var.listener_rule_priority == null || try(var.listener_rule_priority >= 1 && var.listener_rule_priority <= 50000, false)
    error_message = "The listener_rule_priority must be between 1 and 50000."
  }
}

variable "listener_rule_conditions" {
  type = list(object({
    type   = string
    values = list(string)
  }))
  description = "Conditions that route requests to this service. Supported types: host-header, path-pattern, http-header, http-request-method, query-string, source-ip. Defaults to a catch-all /* path rule."
  default = [{
    type   = "path-pattern"
    values = ["/*"]
  }]

  validation {
    condition     = length(var.listener_rule_conditions) > 0
    error_message = "At least one listener rule condition is required."
  }

  validation {
    condition = alltrue([
      for condition in var.listener_rule_conditions :
      contains(["host-header", "path-pattern", "http-header", "http-request-method", "query-string", "source-ip"], condition.type)
    ])
    error_message = "Each listener rule condition type must be one of: host-header, path-pattern, http-header, http-request-method, query-string, source-ip."
  }

  validation {
    condition = alltrue([
      for condition in var.listener_rule_conditions : length(condition.values) > 0
    ])
    error_message = "Each listener rule condition must have at least one value."
  }
}

################################################################################
# ECR Repository
################################################################################

################################################################################
# CloudWatch Alarms
################################################################################

variable "cloudwatch_alarms_creation_enabled" {
  type        = bool
  description = "Create a CloudWatch alarm on unhealthy targets in the workload's target group. Applies only when listener_arn is set."
  default     = true
  nullable    = false
}

variable "cloudwatch_alarm_unhealthy_hosts_threshold" {
  type        = number
  description = "Number of unhealthy targets (UnHealthyHostCount, maximum per period) above which the alarm fires. 0 fires on the first unhealthy target."
  default     = 0
  nullable    = false

  validation {
    condition     = var.cloudwatch_alarm_unhealthy_hosts_threshold >= 0
    error_message = "The cloudwatch_alarm_unhealthy_hosts_threshold must be at least 0."
  }
}

variable "cloudwatch_alarm_evaluation_periods" {
  type        = number
  description = "The number of consecutive periods that must breach the threshold."
  default     = 2
  nullable    = false

  validation {
    condition     = var.cloudwatch_alarm_evaluation_periods >= 1
    error_message = "The cloudwatch_alarm_evaluation_periods must be at least 1."
  }
}

variable "cloudwatch_alarm_period" {
  type        = number
  description = "The period in seconds over which the statistic is applied. ALB metrics are published every minute, so 60 is the shortest useful period."
  default     = 300
  nullable    = false

  validation {
    condition     = contains([60, 300, 900, 3600], var.cloudwatch_alarm_period)
    error_message = "The cloudwatch_alarm_period must be one of: 60, 300, 900, or 3600 seconds."
  }
}

variable "cloudwatch_alarm_actions" {
  type        = list(string)
  description = "ARNs to notify when the alarm enters ALARM, for example an SNS topic."
  default     = []
  nullable    = false

  validation {
    condition     = length(var.cloudwatch_alarm_actions) <= 5 && alltrue([for arn in var.cloudwatch_alarm_actions : can(regex("^arn:", arn))])
    error_message = "Specify at most five action ARNs."
  }
}

variable "cloudwatch_ok_actions" {
  type        = list(string)
  description = "ARNs to notify when the alarm returns to OK."
  default     = []
  nullable    = false

  validation {
    condition     = length(var.cloudwatch_ok_actions) <= 5 && alltrue([for arn in var.cloudwatch_ok_actions : can(regex("^arn:", arn))])
    error_message = "Specify at most five action ARNs."
  }
}

variable "ecr_repository_creation_enabled" {
  type        = bool
  description = "Create an ECR repository for this workload's container image. When true, a repository is provisioned via the containers/ecr submodule."
  default     = false
}

variable "ecr_repository_name" {
  type        = string
  description = "Name of the ECR repository. If null, defaults to var.name."
  default     = null
}

variable "ecr_image_tag_mutability" {
  type        = string
  description = "Tag mutability setting for the ECR repository."
  default     = "MUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.ecr_image_tag_mutability)
    error_message = "The ecr_image_tag_mutability must be 'MUTABLE' or 'IMMUTABLE'."
  }
}

variable "ecr_image_scan_on_push_enabled" {
  type        = bool
  description = "Scan images for vulnerabilities on push."
  default     = true
}

variable "ecr_force_delete_enabled" {
  type        = bool
  description = "Allow the ECR repository to be deleted even when it contains images."
  default     = false
}

variable "ecr_default_lifecycle_policy_enabled" {
  type        = bool
  description = "Apply the submodule's built-in lifecycle policy (expire untagged images and cap retained tagged images)."
  default     = false
}

################################################################################
# Workload release teardown
################################################################################

variable "workload_release_cleanup_enabled" {
  type        = bool
  description = "Uninstall the workload's Helm release when this stack is destroyed. Requires cluster_name, ravion_runner_role_arn, release_name and release_namespace."
  default     = false
}

variable "cluster_name" {
  type        = string
  description = "Name of the EKS cluster the workload runs on. Required when workload_release_cleanup_enabled is true or fargate_profile is set."
  default     = null
}

variable "ravion_runner_role_arn" {
  type        = string
  description = "ARN of the cluster's `<cluster>-ravion-runner` IAM role, assumed via `aws eks get-token` to reach the Kubernetes API when removing the release. Required when workload_release_cleanup_enabled is true."
  default     = null

  validation {
    condition     = var.ravion_runner_role_arn == null || can(regex("^arn:aws[a-zA-Z-]*:iam::[0-9]{12}:role/", var.ravion_runner_role_arn))
    error_message = "ravion_runner_role_arn must be an IAM role ARN."
  }
}

variable "kubernetes_service_enabled" {
  type        = bool
  description = "Whether the workload's chart renders a Kubernetes Service named after the release. Enables the in-cluster service_host, service_port and service_url outputs. The web workload sets it; worker and cron render no Service and leave it off."
  default     = false
}

variable "release_name" {
  type        = string
  description = "Name of the Helm release Ravion installs for this workload. Required when workload_release_cleanup_enabled is true."
  default     = null

  validation {
    condition     = var.release_name == null || can(regex("^[a-z0-9]([a-z0-9-]{0,51}[a-z0-9])?$", var.release_name))
    error_message = "release_name must be 1-53 lowercase letters, numbers, and hyphens, starting and ending with a letter or number."
  }
}

variable "release_namespace" {
  type        = string
  description = "Kubernetes namespace the Helm release is installed into. Required when workload_release_cleanup_enabled is true. The namespace itself is never removed; it may be shared."
  default     = null

  validation {
    condition     = var.release_namespace == null || can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.release_namespace))
    error_message = "release_namespace must be 1-63 lowercase letters, numbers, and hyphens, starting and ending with a letter or number."
  }
}

variable "workload_release_helm_version" {
  type        = string
  description = "Helm version downloaded for the uninstall when no `helm` binary is on the PATH of the machine running `terraform destroy`."
  default     = "v4.2.4"

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.workload_release_helm_version))
    error_message = "workload_release_helm_version must look like vX.Y.Z."
  }
}

variable "workload_release_uninstall_timeout" {
  type        = string
  description = "How long `helm uninstall --wait` waits for the workload's objects to be gone before the destroy fails."
  default     = "10m"
}

################################################################################
# Pod Identity
################################################################################

variable "pod_identity_role_creation_enabled" {
  type        = bool
  description = "Create an IAM role for the workload and bind it to the release's ServiceAccount through EKS Pod Identity, so the AWS SDK in the pods obtains short-lived credentials for it. The EKS analogue of the ECS task role. Requires cluster_name, release_namespace and a ServiceAccount name (release_name or pod_identity_service_account_name), and a cluster running the eks-pod-identity-agent add-on (the plan checks for it)."
  default     = false

  validation {
    condition     = !var.pod_identity_role_creation_enabled || (var.cluster_name != null && var.release_namespace != null && (var.release_name != null || var.pod_identity_service_account_name != null))
    error_message = "pod_identity_role_creation_enabled requires cluster_name, release_namespace, and release_name (or pod_identity_service_account_name): the association binds the role to a ServiceAccount in a namespace on a cluster."
  }
}

variable "pod_identity_role_name" {
  type        = string
  description = "Name of the Pod Identity role. Defaults to `<name>-task`, the same shape as the ECS task role. IAM role names are unique per account, so a workload that also runs on ECS, or on another cluster, needs an explicit name (for example `web-eks-prod`)."
  default     = null

  validation {
    condition     = var.pod_identity_role_name == null || can(regex("^[\\w+=,.@-]{1,64}$", var.pod_identity_role_name))
    error_message = "pod_identity_role_name must be 1-64 characters of letters, digits, and + = , . @ _ -."
  }
}

variable "pod_identity_service_account_name" {
  type        = string
  description = "Kubernetes ServiceAccount the association targets, in release_namespace. Defaults to release_name, which is what the rvn-eks-* charts name the ServiceAccount (fullnameOverride)."
  default     = null
}

variable "pod_identity_managed_policy_arns" {
  type        = list(string)
  description = "Managed IAM policy ARNs to attach to the Pod Identity role."
  default     = []

  validation {
    condition     = alltrue([for arn in var.pod_identity_managed_policy_arns : can(regex("^arn:aws[a-zA-Z-]*:iam::(aws|[0-9]{12}):policy/.+$", arn))])
    error_message = "All pod_identity_managed_policy_arns must be IAM policy ARNs."
  }
}

variable "pod_identity_inline_policies" {
  type        = any
  description = "Inline IAM policies to attach to the Pod Identity role, keyed by policy name. Values are policy documents as HCL/JSON objects, the same shape as compute/ecs_service's task_role_inline_policies."
  default     = {}

  validation {
    condition     = can(keys(var.pod_identity_inline_policies))
    error_message = "The pod_identity_inline_policies must be an object keyed by policy name."
  }
}

################################################################################
# Ravion-managed domains (optional)
################################################################################

variable "cluster_parent_fqdn" {
  type        = string
  description = "Cluster wildcard apex FQDN (pipe from eks_addons.ravion_cluster_domain_fqdn). Set to enable Ravion-managed domains for this service."
  default     = null
}

variable "cluster_https_listener_arn" {
  type        = string
  description = "Cluster ALB HTTPS listener ARN this service attaches to. Pipe eks_addons.public_alb_https_listener_arn for a public service, or private_alb_https_listener_arn for a private one. Required when cluster_parent_fqdn is set."
  default     = null
}

variable "ravion_listener_rule_priority" {
  type        = number
  description = "Listener rule priority (1-50000). 0 = auto-derive from sha256(name)."
  default     = 0
}

variable "ravion_domain_enabled" {
  type        = bool
  description = "Serve the default Ravion domain, <ravion_domain_name>.<cluster apex>, alongside the custom domains."
  default     = true
  nullable    = false

  validation {
    condition = (
      var.ravion_domain_enabled
      || var.cluster_parent_fqdn == null
      || var.cluster_parent_fqdn == ""
      || length([for d in var.domains : d if trimsuffix(trimspace(d), ".") != ""]) > 0
    )
    error_message = "A Ravion-managed service needs at least one domain. Turn on the default Ravion domain or add a custom domain."
  }
}

variable "ravion_domain_name" {
  type        = string
  description = "Subdomain of the default Ravion domain. Defaults to the module given ID or service name."
  default     = null

  validation {
    condition     = var.ravion_domain_name == null || var.ravion_domain_name == "" || can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.ravion_domain_name))
    error_message = "The Ravion subdomain must be 1-63 lowercase letters, numbers, or hyphens, starting and ending with a letter or number."
  }
}

variable "domains" {
  type        = list(string)
  description = "Custom domains, served alongside the default Ravion domain when ravion_domain_enabled is true. One-label cluster names use the wildcard certificate; other domains share a service certificate (max 10)."
  default     = []
}

variable "cluster_alb_dns_name" {
  type        = string
  description = "Cluster ALB DNS name for custom-domain routing records — public_alb_dns_name for a public service, private_alb_dns_name for a private one. Must match the ALB whose listener is in cluster_https_listener_arn."
  default     = null
}

variable "cluster_alb_zone_id" {
  type        = string
  description = "Cluster ALB hosted zone id for custom-domain routing records — public_alb_zone_id for a public service, private_alb_zone_id for a private one. Must match the ALB whose listener is in cluster_https_listener_arn."
  default     = null
}

variable "ravion_aws_account_id" {
  type        = string
  description = "Ravion AwsAccount row id (aws_*). Required when the domains list includes a custom (non-wildcard) domain."
  default     = null
}

variable "module_instance_given_id" {
  type        = string
  description = "The module instance's user-facing given id (injected by the runner as TF_VAR_module_instance_given_id). Used as the auto-FQDN leaf under the cluster wildcard."
  default     = null
}

variable "module_instance_id" {
  type        = string
  description = "The Ravion module instance id (minst_*) that owns this service's Ravion-managed domains/certificate. Injected by the runner as TF_VAR_module_instance_id inside a stack run; set it explicitly for external/API-key runs. Required when use_ravion_managed_domains = true."
  default     = null
}

variable "ravion_aws_region" {
  type        = string
  description = "AWS region the per-service cert lives in. Defaults to the module region."
  default     = null
}

variable "gateway_api_enabled" {
  type        = bool
  description = "Prepare Gateway API routing alongside the existing ALB. This alone does not switch DNS or remove legacy targets."
  default     = false
}

variable "gateway_routing_phase" {
  type        = string
  description = "Prepare routes first. Select cutover after verifying the Gateway route, then retire only after DNS has switched and legacy traffic has drained."
  default     = "prepare"

  validation {
    condition     = contains(["prepare", "cutover", "retire"], var.gateway_routing_phase)
    error_message = "gateway_routing_phase must be prepare, cutover or retire."
  }
}

variable "gateway_alb_dns_name" {
  type        = string
  description = "DNS name of the Gateway-managed ALB to use at cutover."
  default     = null
}

variable "gateway_alb_zone_id" {
  type        = string
  description = "Route 53 hosted zone ID of the Gateway-managed ALB (from eks_addons.public_gateway_alb_zone_id or private_gateway_alb_zone_id)."
  default     = null
}

variable "gateway_api_wildcard_dns_enabled" {
  type        = bool
  description = "True when the cluster's Ravion-managed wildcard domain (*.<apex>) points at the Gateway-managed ALB (from eks_addons.gateway_api_cluster_domain_routing_enabled). While false, wildcard-covered service domains keep their legacy Terraform ALB rule so traffic never blackholes."
  default     = false
}

variable "gateway_subnet_ids" {
  type        = list(string)
  description = "Subnet IDs of the Gateway-managed ALB, looked up so load_balancer_subnet_cidr_blocks keeps admitting Gateway health checks and forwarded requests in the workload's NetworkPolicy."
  default     = []
}
