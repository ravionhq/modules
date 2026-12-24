################################################################################
# General
################################################################################

variable "name" {
  type        = string
  description = "Name of the load balancer and the prefix of every other resource."

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$", var.name))
    error_message = "The name must be 1-32 lowercase letters, numbers, and hyphens, starting and ending with a letter or number."
  }
}

variable "tags" {
  type        = map(string)
  description = "A map of tags to assign to all resources."
  default     = {}
}

variable "region" {
  type        = string
  description = "AWS region. When null, the provider's configured region is used."
  default     = null
}

################################################################################
# Ravion
################################################################################

variable "module_instance_id" {
  type        = string
  description = "The Ravion module instance id (minst_*) of this App Cluster. The wildcard certificate and custom domains are allocated to it. Injected by the runner as TF_VAR_module_instance_id inside a stack run; set it explicitly for external runs."

  validation {
    condition     = can(regex("^minst_[0-9A-Za-z]+$", var.module_instance_id))
    error_message = "The module_instance_id must be a Ravion module instance id: minst_ followed by letters and numbers."
  }
}

variable "ravion_aws_account_id" {
  type        = string
  description = "Ravion AWS account record id the certificates are issued in. When null, it is detected from the AWS credentials of the run."
  default     = null
}

variable "ravion_api_url" {
  type        = string
  description = "Origin of the Ravion API the router connects to. A port other than 443 is added to the router's outbound rules. Injected by the runner as TF_VAR_ravion_api_url inside a stack run. When null, the router may reach port 443 only."
  default     = null

  validation {
    condition     = var.ravion_api_url == null || can(regex("^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$", var.ravion_api_url))
    error_message = "The ravion_api_url must be an HTTPS origin with no path or trailing slash, such as https://api.ravion.com."
  }
}

################################################################################
# Domain
################################################################################

variable "ravion_domain_name" {
  type        = string
  description = "Free-form name leaf for the wildcard domain apps are served under (becomes *.<name>.<ravion-apex>). Defaults to the module instance given id."
  default     = null

  validation {
    condition     = var.ravion_domain_name == null || var.ravion_domain_name == "" || can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.ravion_domain_name))
    error_message = "The ravion_domain_name must be one DNS label: 1-63 lowercase letters, numbers, and hyphens, starting and ending with a letter or number."
  }
}

variable "module_instance_given_id" {
  type        = string
  description = "The module instance's user-facing given id (injected by the runner as TF_VAR_module_instance_given_id). Used as the default leaf for the Ravion wildcard domain."
  default     = null
}

variable "domains" {
  type        = list(string)
  description = "Custom wildcard domains attached to the load balancer beside the Ravion wildcard domain. Each entry is *.<domain> in a DNS zone you control, and every app is also served one label below it. Ravion issues one certificate for all entries and attaches it to the TLS listener; add the DNS records it provides at your DNS provider."
  default     = []

  validation {
    condition = alltrue([
      for domain in var.domains :
      can(regex("^\\*\\.([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", lower(trimsuffix(trimspace(domain), "."))))
      if trimsuffix(trimspace(domain), ".") != ""
    ])
    error_message = "Each entry of domains must be a wildcard domain: *. followed by a domain name of two or more labels, such as *.apps.example.com."
  }

  validation {
    condition     = length(var.domains) <= 10
    error_message = "The domains list holds at most 10 entries: they share one certificate."
  }

  # The longest app hostname below a custom domain, <app>-<port name>.<domain>,
  # adds 62 characters to it, and a domain name holds at most 253.
  validation {
    condition = alltrue([
      for domain in var.domains :
      length(trimprefix(lower(trimsuffix(trimspace(domain), ".")), "*.")) <= 191
    ])
    error_message = "Each entry of domains must be at most 191 characters long without its *., so that every app hostname below it is a valid domain name."
  }
}

################################################################################
# Network
################################################################################

variable "vpc_id" {
  type        = string
  description = "The VPC the load balancer and the router run in. The router reaches the app port range, 20000-20999, in every IPv4 range of the VPC, where the execution environment's sandbox hosts run."

  validation {
    condition     = can(regex("^vpc-", var.vpc_id))
    error_message = "The vpc_id must be a valid VPC ID starting with 'vpc-'."
  }
}

variable "public_subnet_ids" {
  type        = list(string)
  description = "Public subnets for the internet-facing load balancer."

  validation {
    condition     = length(var.public_subnet_ids) >= 1 && alltrue([for subnet in var.public_subnet_ids : can(regex("^subnet-", subnet))])
    error_message = "The public_subnet_ids must hold at least one subnet ID starting with 'subnet-'."
  }
}

variable "router_subnet_ids" {
  type        = list(string)
  description = "Subnets the ECS Fargate router service runs in, across at least two Availability Zones covered by public_subnet_ids. The tasks need a way out to the internet: private subnets with a NAT gateway, or public subnets with router_public_ip_enabled."

  validation {
    condition     = length(var.router_subnet_ids) >= 1 && alltrue([for subnet in var.router_subnet_ids : can(regex("^subnet-", subnet))])
    error_message = "The router_subnet_ids must hold at least one subnet ID starting with 'subnet-'."
  }
}

variable "router_public_ip_enabled" {
  type        = bool
  description = "Give each router task a public IP address. Needed when router_subnet_ids are public subnets, as in a VPC without a NAT gateway. Only the load balancer can reach the tasks either way."
  default     = false
  nullable    = false
}

variable "sandbox_host_security_group_id" {
  type        = string
  description = "Security group ID of the execution environment's sandbox hosts. When set (injected as TF_VAR_sandbox_host_security_group_id inside a Ravion stack run), this module adds the ingress rule allowing the router security group to reach TCP 20000-20999 on the hosts."
  default     = null

  validation {
    condition     = var.sandbox_host_security_group_id == null || var.sandbox_host_security_group_id == "" || can(regex("^sg-[0-9a-f]+$", var.sandbox_host_security_group_id))
    error_message = "The sandbox_host_security_group_id must be a valid AWS security group ID starting with 'sg-'."
  }
}

variable "ingress_cidr_blocks" {
  type        = list(string)
  description = "IPv4 CIDR blocks allowed to reach the load balancer on ports 443 and 80. An empty list allows none."
  default     = ["0.0.0.0/0"]

  validation {
    condition     = alltrue([for cidr in var.ingress_cidr_blocks : can(cidrhost(cidr, 0))])
    error_message = "All ingress_cidr_blocks must be valid IPv4 CIDR blocks."
  }
}

variable "ssl_policy" {
  type        = string
  description = "Security policy of the TLS listener."
  default     = "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"

  validation {
    condition     = can(regex("^ELBSecurityPolicy-", var.ssl_policy))
    error_message = "The ssl_policy must be an Elastic Load Balancing security policy name starting with 'ELBSecurityPolicy-'."
  }
}

################################################################################
# Router (ECS Fargate)
################################################################################

variable "router_image" {
  type        = string
  description = "Container image URI for the App Cluster router running on ECS Fargate."
  default     = "public.ecr.aws/a8z1i1r2/app-router:latest"

  validation {
    condition     = length(trimspace(var.router_image)) > 0
    error_message = "The router_image must not be empty."
  }
}

variable "router_cpu" {
  type        = number
  description = "CPU units allocated to each ECS Fargate router task (256 = 0.25 vCPU, 512 = 0.5 vCPU, 1024 = 1 vCPU, 2048 = 2 vCPU, 4096 = 4 vCPU)."
  default     = 256

  validation {
    condition     = contains([256, 512, 1024, 2048, 4096], var.router_cpu)
    error_message = "The router_cpu must be a valid Fargate CPU size: 256, 512, 1024, 2048, or 4096."
  }
}

variable "router_memory" {
  type        = number
  description = "Memory in MiB allocated to each ECS Fargate router task. Must be a valid Fargate memory size for router_cpu."
  default     = 512

  validation {
    condition = (
      (var.router_cpu == 256 && contains([512, 1024, 2048], var.router_memory)) ||
      (var.router_cpu == 512 && var.router_memory >= 1024 && var.router_memory <= 4096 && var.router_memory % 1024 == 0) ||
      (var.router_cpu == 1024 && var.router_memory >= 2048 && var.router_memory <= 8192 && var.router_memory % 1024 == 0) ||
      (var.router_cpu == 2048 && var.router_memory >= 4096 && var.router_memory <= 16384 && var.router_memory % 1024 == 0) ||
      (var.router_cpu == 4096 && var.router_memory >= 8192 && var.router_memory <= 30720 && var.router_memory % 1024 == 0)
    )
    error_message = "The router_memory must be a valid AWS Fargate memory size (MiB) for the chosen router_cpu."
  }
}

variable "router_architecture" {
  type        = string
  description = "CPU architecture for ECS Fargate router tasks: ARM64 (Graviton, recommended) or X86_64."
  default     = "ARM64"

  validation {
    condition     = contains(["ARM64", "X86_64"], var.router_architecture)
    error_message = "The router_architecture must be ARM64 or X86_64."
  }
}

variable "router_min_tasks" {
  type        = number
  description = "Minimum number of router tasks to run. Use at least 2 across multiple Availability Zones for high availability."
  default     = 1

  validation {
    condition     = var.router_min_tasks >= 1 && floor(var.router_min_tasks) == var.router_min_tasks
    error_message = "The router_min_tasks must be a whole number of at least 1."
  }
}

variable "router_max_tasks" {
  type        = number
  description = "Maximum number of router tasks. Set above the minimum to allow automatic scaling."
  default     = 1

  validation {
    condition     = var.router_max_tasks >= var.router_min_tasks && floor(var.router_max_tasks) == var.router_max_tasks
    error_message = "The router_max_tasks must be a whole number greater than or equal to router_min_tasks."
  }
}

variable "router_use_spot" {
  type        = bool
  description = "Run additional router tasks beyond a base of 1 on-demand task on Fargate Spot to reduce cost."
  default     = false
}

variable "router_log_retention_days" {
  type        = number
  description = "Days to retain router container logs in CloudWatch Logs. Set to 0 to never expire."
  default     = 30

  validation {
    condition     = contains([0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.router_log_retention_days)
    error_message = "The router_log_retention_days must be 0 or a valid CloudWatch Logs retention period."
  }
}

variable "router_log_kms_key_id" {
  type        = string
  description = "Optional KMS key ARN to encrypt the router's CloudWatch log group."
  default     = null
}

variable "ecs_exec_enabled" {
  type        = bool
  description = "Enable Amazon ECS Exec on router tasks for operator debugging."
  default     = false
}

################################################################################
# App secrets
################################################################################

variable "execution_environment_id" {
  type        = string
  description = "The Ravion execution environment (ee_*) whose sandbox pool runs the apps. Only the role of its sandbox hosts (rvn-sandbox-host-<execution environment id>) may assume the apps' secrets role."
  nullable    = false

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]+$", var.execution_environment_id))
    error_message = "execution_environment_id must be a Ravion execution environment ID, e.g. 'ee_01abc'."
  }
}

variable "secrets" {
  type = list(object({
    name       = string
    value_from = string
  }))
  description = "Secrets the cluster's apps may read, each as the environment variable `name`. An app names the ones it wants under `secrets:` in ravion-app.yaml. value_from is the ARN of a Secrets Manager secret, optionally followed by `:<JSON key>:<version stage>:<version ID>`, or the ARN of an SSM parameter. Each app's sandbox reads them itself, as a role this module creates, which can read these and nothing else. Ravion's own roles are not trusted by it."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for s in var.secrets : can(regex("^[A-Za-z_][A-Za-z0-9_]*$", s.name)) && !startswith(s.name, "RAVION_")])
    error_message = "Each secret name must be a valid environment variable name that does not start with RAVION_."
  }

  validation {
    condition     = length(distinct([for s in var.secrets : s.name])) == length(var.secrets)
    error_message = "Each secret name must be listed once."
  }

  validation {
    condition     = alltrue([for s in var.secrets : can(regex("^arn:[^:]*:(secretsmanager:[^:]*:[0-9]{12}:secret:[^:*?]+(:[^:*?]*){0,3}|ssm:[^:]*:[0-9]{12}:parameter/[^:*?]+)$", s.value_from))])
    error_message = "Each value_from must be the full ARN of one Secrets Manager secret, optionally followed by :<JSON key>:<version stage>:<version ID>, or of one SSM parameter, without wildcards, e.g. 'arn:aws:secretsmanager:us-east-2:111122223333:secret:shop-AbCdEf:DATABASE_URL::' or 'arn:aws:ssm:us-east-2:111122223333:parameter/shop/token'."
  }
}

variable "secret_kms_key_arns" {
  type        = list(string)
  description = "Customer-managed KMS key ARNs the secrets are encrypted with. Only needed for a customer-managed key; the AWS-managed aws/secretsmanager and aws/ssm keys need no grant."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for arn in var.secret_kms_key_arns : can(regex("^arn:[^:]*:kms:", arn))])
    error_message = "All secret_kms_key_arns must be KMS key ARNs."
  }
}
