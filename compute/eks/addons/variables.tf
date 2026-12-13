################################################################################
# General
################################################################################

variable "name" {
  type        = string
  description = "Name slug for everything this stack creates: the shared load balancers and their security groups (<name>-pub, <name>-priv, <name>-pub-nlb, <name>-priv-nlb), the Pod Identity roles (<name>-external-secrets, <name>-karpenter, <name>-karpenter-node, ...), the Loki bucket, the log group, the AMP alias and the Karpenter interruption queue. Defaults to the cluster name. Set it when another stack in the account already uses those names, for example an ECS cluster with the same name whose ALB is called <cluster>-pub. The cluster itself is always addressed by cluster_name."
  default     = null

  validation {
    condition     = var.name == null || can(regex("^[A-Za-z0-9][A-Za-z0-9-]{0,22}$", var.name))
    error_message = "The name must be 1-23 characters of letters, digits and hyphens, starting with a letter or digit, so that <name>-priv-nlb fits the 32-character load balancer name limit."
  }
}

variable "load_balancer_access_logs_retention_days" {
  type        = number
  description = "Days the buckets created for load balancer access logs keep their objects. Applies to every shared ALB and NLB whose access logs are enabled without an existing bucket. Defaults to a year, like every other log the EKS modules keep."
  default     = 365

  validation {
    condition     = var.load_balancer_access_logs_retention_days >= 1 && var.load_balancer_access_logs_retention_days <= 3650
    error_message = "The load_balancer_access_logs_retention_days must be between 1 and 3650."
  }
}

variable "cluster_name" {
  type        = string
  description = "Name of the existing EKS cluster to install add-ons onto."

  validation {
    condition     = can(regex("^[0-9A-Za-z][A-Za-z0-9-_]{0,99}$", var.cluster_name))
    error_message = "The cluster_name must be 1-100 characters: start with alphanumeric, then alphanumerics, hyphens, or underscores (EKS cluster name constraints)."
  }
}

variable "region" {
  type        = string
  description = "AWS region. When null, the provider's configured region is used."
  default     = null
}

variable "tags" {
  type        = map(string)
  description = "A map of tags applied to EC2 instances launched by the default Karpenter NodePool."
  default     = {}
}

################################################################################
# Zone-local routing
################################################################################

variable "topology_aware_routing_enabled" {
  type        = bool
  description = "Patch the kube-dns Service with trafficDistribution: PreferClose so DNS lookups stay in the caller's availability zone; the compute/eks composite spreads the CoreDNS pods to match. Disabling destroys the patch release, whose pre-delete hook clears the field again. Needs Kubernetes 1.31+; older API servers ignore the field."
  default     = true
  nullable    = false
}

variable "kubectl_image" {
  type        = string
  description = "kubectl image (repository:tag) the kube-dns patch Jobs and the volume resizer run. Pinned; override for clusters that must pull from a private mirror."
  default     = "registry.k8s.io/kubectl:v1.36.4"
  nullable    = false

  validation {
    condition     = can(regex("^(.*):([^:/]+)$", var.kubectl_image))
    error_message = "kubectl_image must be a repository:tag reference."
  }
}

################################################################################
# AWS Load Balancer Controller
################################################################################

variable "aws_load_balancer_controller_enabled" {
  type        = bool
  description = "Install the AWS Load Balancer Controller even when no shared load balancer is enabled, e.g. to provision ALBs/NLBs directly from Ingress and LoadBalancer resources. The controller is installed automatically whenever any shared load balancer is enabled, since workload target registration (TargetGroupBinding) depends on it."
  default     = false
}

variable "aws_load_balancer_controller_chart_version" {
  type        = string
  description = "Version of the aws-load-balancer-controller Helm chart to install. CRDs are upgraded from the same version and retained on uninstall; the controller's TargetGroupBinding requeue setting needs 3.2.0 or newer."
  default     = "3.5.0"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.aws_load_balancer_controller_chart_version))
    error_message = "The aws_load_balancer_controller_chart_version must be a semantic version like '3.5.0' (no leading 'v')."
  }
}

variable "aws_load_balancer_controller_namespace" {
  type        = string
  description = "Namespace the controller is installed into. Must match the Pod Identity association created by the compute/eks stack."
  default     = "kube-system"
}

variable "aws_load_balancer_controller_service_account" {
  type        = string
  description = "Service account name for the controller. Must match the Pod Identity association created by the compute/eks stack."
  default     = "aws-load-balancer-controller"
}

variable "aws_load_balancer_controller_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the aws-load-balancer-controller chart values (later entries win)."
  default     = []
}

################################################################################
# EBS CSI Driver
################################################################################

variable "ebs_csi_driver_enabled" {
  type        = bool
  description = "Install the aws-ebs-csi-driver add-on and its Pod Identity role. Enabled by default for the Prometheus and Tempo working volumes; disable when another provisioner supplies persistent storage."
  default     = true
}

variable "ebs_csi_addon_version" {
  type        = string
  description = "Pinned version for the aws-ebs-csi-driver add-on. When null, the module tracks the most recent version compatible with the cluster's Kubernetes version and upgrades it in place on apply."
  default     = null
}

variable "ebs_csi_addon_configuration_values" {
  type        = string
  description = "JSON string of add-on configuration overrides for aws-ebs-csi-driver."
  default     = null
}

variable "ebs_default_storage_class_enabled" {
  type        = bool
  description = "Create an encrypted gp3 StorageClass named `gp3` with volume expansion allowed, and make it the cluster default. Requires ebs_csi_driver_enabled. Fails to install if a StorageClass named `gp3` already exists and was not created by this module."
  default     = true
  nullable    = false
}

variable "statefulset_volume_expansion_enabled" {
  type        = bool
  description = "Let a StatefulSet update through when the only volumeClaimTemplate change is a larger storage request, and grow the existing PersistentVolumeClaims online to match. Without it, the API server rejects the update and the deploy fails. Requires ebs_csi_driver_enabled and Kubernetes 1.36+ (MutatingAdmissionPolicy); on older clusters it is skipped with a warning."
  default     = true
  nullable    = false
}

variable "busybox_image" {
  type        = string
  description = "Statically linked busybox image (repository:tag) that supplies a shell to the volume resizer, which otherwise runs the kubectl image. Pinned; override for clusters that must pull from a private mirror."
  default     = "public.ecr.aws/docker/library/busybox:1.37.0-musl"
  nullable    = false

  validation {
    condition     = can(regex("^(.*):([^:/]+)$", var.busybox_image))
    error_message = "busybox_image must be a repository:tag reference."
  }
}

################################################################################
# CloudWatch Observability (Container Insights)
#
# CloudWatch is a provider in logs_providers / metrics_providers now, not a
# section of its own. The variables below are what the provider reads; see
# observability.tf for the selection logic.
################################################################################

variable "cloudwatch_observability_addon_version" {
  type        = string
  description = "Pinned version for the amazon-cloudwatch-observability add-on. When null, the module tracks the most recent version compatible with the cluster's Kubernetes version and upgrades it in place on apply."
  default     = null
}

variable "cloudwatch_observability_addon_configuration_values" {
  type        = string
  description = "JSON string of add-on configuration overrides for amazon-cloudwatch-observability."
  default     = null
}

################################################################################
# External Secrets Operator
################################################################################

variable "eso_enabled" {
  type        = bool
  description = "Install the External Secrets Operator, its Pod Identity role, and the Ravion ClusterSecretStores. Workloads then reference Secrets Manager secrets and SSM parameters by ARN and ESO materializes them into Kubernetes Secrets, so secret values never pass through Ravion, Helm values, or release history."
  default     = true
}

variable "eso_chart_version" {
  type        = string
  description = "Version of the external-secrets Helm chart to install."
  default     = "2.11.0"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.eso_chart_version))
    error_message = "The eso_chart_version must be a semantic version like '2.11.0' (no leading 'v')."
  }
}

variable "eso_namespace" {
  type        = string
  description = "Kubernetes namespace the External Secrets Operator is installed into. Created if it does not exist."
  default     = "external-secrets"
  nullable    = false
}

variable "eso_service_account" {
  type        = string
  description = "Service account name for the External Secrets Operator controller. Must match the chart's service account, since the Pod Identity association binds credentials to this name."
  default     = "external-secrets"
  nullable    = false
}

variable "eso_secret_and_parameter_arns" {
  type        = list(string)
  description = "Secrets Manager secret and SSM parameter ARNs (wildcards allowed) the operator may read. When empty, the role can read every secret and parameter in this account and region. Set this to scope the role down, or to grant access to other regions and accounts."
  default     = []

  validation {
    condition     = alltrue([for arn in var.eso_secret_and_parameter_arns : can(regex("^arn:[^:]*:(secretsmanager|ssm):", arn))])
    error_message = "All eso_secret_and_parameter_arns must be Secrets Manager or SSM ARNs, e.g. 'arn:aws:secretsmanager:us-east-2:111122223333:secret:prod/*' or 'arn:aws:ssm:us-east-2:111122223333:parameter/prod/*'."
  }
}

variable "eso_kms_key_arns" {
  type        = list(string)
  description = "Customer-managed KMS key ARNs the operator may decrypt with. Only needed for secrets or parameters encrypted with a customer-managed key; the AWS-managed aws/secretsmanager and aws/ssm keys need no explicit grant."
  default     = []

  validation {
    condition     = alltrue([for arn in var.eso_kms_key_arns : can(regex("^arn:[^:]*:kms:", arn))])
    error_message = "All eso_kms_key_arns must be valid KMS key ARNs."
  }
}

variable "eso_allowed_namespaces" {
  type        = list(string)
  description = "Namespaces whose ExternalSecrets may read through the module's ClusterSecretStores. Empty means the Ravion Operator's workload namespaces (ravion_operator_namespace_scope plus deploy namespaces). The plan fails if the resulting list is empty while the stores are created, so the stores are never left open to every namespace. The Secrets Manager and SSM ARN scope still applies on top."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for namespace in var.eso_allowed_namespaces : can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", namespace))])
    error_message = "Each eso_allowed_namespaces entry must be a valid Kubernetes namespace (1-63 lowercase letters, digits, or hyphens, starting and ending with a letter or digit)."
  }
}

variable "eso_cluster_secret_stores_creation_enabled" {
  type        = bool
  description = "Create the Ravion ClusterSecretStores. Disable to manage SecretStore resources yourself; workload charts then need their own store reference."
  default     = true
}

variable "eso_secrets_manager_store_name" {
  type        = string
  description = "Name of the cluster-scoped AWS Secrets Manager store. This is the store name Ravion app charts default to."
  default     = "ravion-aws"
  nullable    = false
}

variable "eso_parameter_store_store_name" {
  type        = string
  description = "Name of the cluster-scoped AWS SSM Parameter Store store. A separate store is required because ESO's AWS provider takes a single service per store."
  default     = "ravion-aws-parameter-store"
  nullable    = false
}

variable "eso_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the external-secrets chart values, after the values this module derives (CRD install, service account). Later entries win."
  default     = []
}

################################################################################
# Karpenter
################################################################################

variable "karpenter_enabled" {
  type        = bool
  description = "Install Karpenter end to end: controller and node IAM roles, Pod Identity association, instance profile, interruption queue, EventBridge rules, the controller Helm charts, and (optionally) a default NodePool."
  default     = true
}

variable "ravion_runner_role_arn" {
  type        = string
  description = "IAM role assumed by `aws eks get-token` to authenticate to the Kubernetes API (ravion_runner_role_arn output of the compute/eks stack). When null, the identity running Terraform is used directly and must already have cluster access."
  default     = null

  validation {
    condition     = var.ravion_runner_role_arn == null || can(regex("^arn:aws", var.ravion_runner_role_arn))
    error_message = "The ravion_runner_role_arn must be an IAM role ARN starting with 'arn:aws'."
  }
}

variable "karpenter_controller_namespace" {
  type        = string
  description = "Kubernetes namespace where the Karpenter controller is installed."
  default     = "kube-system"
  nullable    = false
}

variable "karpenter_controller_service_account" {
  type        = string
  description = "Kubernetes service account name for the Karpenter controller."
  default     = "karpenter"
  nullable    = false
}

variable "karpenter_node_role_additional_managed_policy_arns" {
  type        = list(string)
  description = "Extra managed policy ARNs to attach to the Karpenter-launched node role."
  default     = []
}

variable "karpenter_chart_version" {
  type        = string
  description = "Version of the Karpenter Helm chart (and karpenter-crd chart) to install."
  default     = "1.14.1"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.karpenter_chart_version))
    error_message = "The karpenter_chart_version must be a semantic version like '1.14.1' (no leading 'v')."
  }
}

variable "karpenter_interruption_queue_name" {
  type        = string
  description = "Name for the SQS interruption queue. When null, defaults to 'karpenter-<cluster_name>'."
  default     = null
}

variable "karpenter_interruption_queue_message_retention_seconds" {
  type        = number
  description = "Message retention for the Karpenter interruption queue."
  default     = 300
}

variable "karpenter_helm_values" {
  type        = list(string)
  description = "Additional YAML documents merged into the Karpenter Helm chart values, after the values this module derives (cluster name, interruption queue, service account). Later entries win."
  default     = []
}

################################################################################
# Default NodePool
################################################################################

variable "karpenter_default_node_pool_creation_enabled" {
  type        = bool
  description = "Create a general-purpose default NodePool and EC2NodeClass so Karpenter can provision nodes out of the box. Disable to manage NodePools yourself."
  default     = true
}

variable "keda_enabled" {
  type        = bool
  description = "Install KEDA and its CRDs for event-driven workload autoscaling. Scaling triggers are configured separately on workloads."
  default     = false
  nullable    = false
}

variable "keda_namespace" {
  type        = string
  description = "Namespace for KEDA's operator, metrics API server and admission webhooks."
  default     = "keda"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.keda_namespace))
    error_message = "The keda_namespace must be a valid Kubernetes namespace name."
  }
}

variable "keda_chart_version" {
  type        = string
  description = "Pinned KEDA Helm chart version. Verify Kubernetes compatibility before upgrading or enabling."
  default     = "2.20.2"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.keda_chart_version))
    error_message = "The keda_chart_version must be a pinned major.minor.patch version."
  }
}

variable "keda_helm_values" {
  type        = list(string)
  description = "Additional KEDA Helm values documents. Overrides can change controller placement and installed components; do not put credentials in values."
  default     = []
  nullable    = false
}

variable "cert_manager_enabled" {
  type        = bool
  description = "Install cert-manager and its CRDs to issue and renew TLS certificates in the cluster. Issuers and Certificates are configured separately."
  default     = false
  nullable    = false
}

variable "cert_manager_namespace" {
  type        = string
  description = "Namespace for cert-manager's controller, webhook and CA injector."
  default     = "cert-manager"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.cert_manager_namespace))
    error_message = "The cert_manager_namespace must be a valid Kubernetes namespace name."
  }
}

variable "cert_manager_chart_version" {
  type        = string
  description = "Pinned cert-manager Helm chart version, such as v1.21.2. Verify Kubernetes compatibility before upgrading or enabling."
  default     = "v1.21.2"
  nullable    = false

  validation {
    condition     = can(regex("^v?[0-9]+\\.[0-9]+\\.[0-9]+$", var.cert_manager_chart_version))
    error_message = "The cert_manager_chart_version must be a pinned major.minor.patch version, such as v1.21.2."
  }
}

variable "cert_manager_helm_values" {
  type        = list(string)
  description = "Additional cert-manager Helm values documents. Overrides can change placement, replicas and installed components; do not put credentials in values."
  default     = []
  nullable    = false
}

variable "karpenter_spot_warm_min_instances" {
  type        = number
  description = "Minimum number of Spot instances in a static warm NodePool. A positive value enables alpha static Spot capacity; zero disables the feature. Workloads must tolerate and select Spot capacity to use it."
  default     = 0
  nullable    = false

  validation {
    condition     = var.karpenter_spot_warm_min_instances >= 0 && var.karpenter_spot_warm_min_instances == floor(var.karpenter_spot_warm_min_instances)
    error_message = "The karpenter_spot_warm_min_instances must be a non-negative integer."
  }

  validation {
    condition     = var.karpenter_spot_warm_min_instances == 0 || (var.karpenter_enabled && var.karpenter_default_node_pool_creation_enabled)
    error_message = "The karpenter_spot_warm_min_instances requires both karpenter_enabled and karpenter_default_node_pool_creation_enabled to be true when nonzero."
  }

  validation {
    condition = var.karpenter_spot_warm_min_instances == 0 || try(
      tonumber(split(".", var.karpenter_chart_version)[0]) > 1 ||
      (
        tonumber(split(".", var.karpenter_chart_version)[0]) == 1 &&
        tonumber(split(".", var.karpenter_chart_version)[1]) >= 8
      ),
      false,
    )
    error_message = "The karpenter_chart_version must be at least 1.8.0 when karpenter_spot_warm_min_instances is nonzero because static NodePools require Karpenter's staticCapacity feature gate."
  }
}

variable "node_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs (node_subnet_ids output of the compute/eks stack). Used by the default Karpenter NodePool to launch nodes and by internal load balancers. Required when Karpenter's default NodePool, the private ALB, or the private NLB is enabled."
  default     = null

  validation {
    condition     = var.node_subnet_ids == null || alltrue([for s in coalesce(var.node_subnet_ids, []) : can(regex("^subnet-", s))])
    error_message = "All node_subnet_ids must start with 'subnet-'."
  }

  validation {
    condition     = !(var.karpenter_enabled && var.karpenter_default_node_pool_creation_enabled) || (var.node_subnet_ids != null && length(coalesce(var.node_subnet_ids, [])) >= 1)
    error_message = "node_subnet_ids is required when karpenter_enabled and karpenter_default_node_pool_creation_enabled are true."
  }

  validation {
    condition     = !(var.private_alb_creation_enabled || var.private_nlb_creation_enabled) || (var.node_subnet_ids != null && length(coalesce(var.node_subnet_ids, [])) >= 1)
    error_message = "node_subnet_ids is required when private_alb_creation_enabled or private_nlb_creation_enabled is true."
  }
}

variable "cluster_security_group_id" {
  type        = string
  description = "EKS-managed cluster security group (cluster_security_group_id output of the compute/eks stack). Attached to Karpenter-launched nodes and opened to shared load balancers so they can reach pods. Required when Karpenter's default NodePool or any shared load balancer is enabled."
  default     = null

  validation {
    condition     = var.cluster_security_group_id == null || can(regex("^sg-", var.cluster_security_group_id))
    error_message = "The cluster_security_group_id must be a valid security group ID starting with 'sg-'."
  }

  validation {
    condition     = !(var.karpenter_enabled && var.karpenter_default_node_pool_creation_enabled) || var.cluster_security_group_id != null
    error_message = "cluster_security_group_id is required when karpenter_enabled and karpenter_default_node_pool_creation_enabled are true."
  }

  validation {
    condition     = !(var.public_alb_creation_enabled || var.private_alb_creation_enabled || var.public_nlb_creation_enabled || var.private_nlb_creation_enabled) || var.cluster_security_group_id != null
    error_message = "cluster_security_group_id is required when any shared load balancer is enabled."
  }
}

################################################################################
# Shared Load Balancers
################################################################################

variable "public_subnet_ids" {
  type        = list(string)
  description = "Public subnet IDs for internet-facing load balancers (public_subnet_ids output of the compute/eks stack). Required when the public ALB or public NLB is enabled."
  default     = []

  validation {
    condition     = alltrue([for s in var.public_subnet_ids : can(regex("^subnet-", s))])
    error_message = "All public_subnet_ids must start with 'subnet-'."
  }

  validation {
    condition     = !(var.public_alb_creation_enabled || var.public_nlb_creation_enabled) || length(var.public_subnet_ids) >= 1
    error_message = "public_subnet_ids is required when public_alb_creation_enabled or public_nlb_creation_enabled is true."
  }
}

variable "load_balancer_deletion_protection_enabled" {
  type        = bool
  description = "Enable deletion protection on the shared load balancers."
  default     = false
}

variable "load_balancer_alarm_actions" {
  type        = list(string)
  description = "Action ARNs invoked when a shared ALB alarm (5xx, response time, unhealthy targets) enters ALARM. Empty disables direct actions."
  default     = []
  nullable    = false

  validation {
    condition     = length(var.load_balancer_alarm_actions) <= 5 && alltrue([for arn in var.load_balancer_alarm_actions : can(regex("^arn:", arn))])
    error_message = "Specify at most five action ARNs."
  }
}

variable "load_balancer_alarm_ok_actions" {
  type        = list(string)
  description = "Action ARNs invoked when a shared ALB alarm returns to OK. Empty disables direct recovery actions."
  default     = []
  nullable    = false

  validation {
    condition     = length(var.load_balancer_alarm_ok_actions) <= 5 && alltrue([for arn in var.load_balancer_alarm_ok_actions : can(regex("^arn:", arn))])
    error_message = "Specify at most five action ARNs."
  }
}

################################################################################
# Public ALB
################################################################################

variable "public_alb_creation_enabled" {
  type        = bool
  description = "Create a shared public (internet-facing) Application Load Balancer that workloads attach to via TargetGroupBinding."
  default     = false
}

variable "public_alb_https_enabled" {
  type        = bool
  description = "Enable HTTPS listener on the public ALB."
  default     = false
}

variable "public_alb_certificate_arns" {
  type        = list(string)
  description = "ACM certificate ARNs for the public ALB HTTPS listener. The first ARN is used as the default certificate; the rest are attached for SNI."
  default     = []

  validation {
    condition     = alltrue([for arn in var.public_alb_certificate_arns : can(regex("^arn:aws:acm:", arn))])
    error_message = "All public_alb_certificate_arns must be valid ACM certificate ARNs."
  }
}

variable "public_alb_ssl_policy" {
  type        = string
  description = "The SSL policy for the public ALB HTTPS listener."
  default     = "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"
}

variable "public_alb_idle_timeout" {
  type        = number
  description = "The idle timeout for the public ALB in seconds."
  default     = 60

  validation {
    condition     = var.public_alb_idle_timeout >= 1 && var.public_alb_idle_timeout <= 4000
    error_message = "The public_alb_idle_timeout must be between 1 and 4000 seconds."
  }
}

variable "public_alb_ingress_cidr_blocks" {
  type        = list(string)
  description = "IPv4 CIDR blocks allowed to access the public ALB."
  default     = ["0.0.0.0/0"]

  validation {
    condition     = alltrue([for cidr in var.public_alb_ingress_cidr_blocks : can(cidrhost(cidr, 0))])
    error_message = "All public_alb_ingress_cidr_blocks must be valid IPv4 CIDR blocks."
  }
}

variable "public_alb_ingress_ipv6_cidr_blocks" {
  type        = list(string)
  description = "IPv6 CIDR blocks allowed to access the public ALB."
  default     = ["::/0"]
}

variable "public_alb_ingress_security_group_ids" {
  type        = list(string)
  description = "Security group IDs whose members are allowed to access the public ALB."
  default     = []

  validation {
    condition     = alltrue([for sg in var.public_alb_ingress_security_group_ids : can(regex("^sg-", sg))])
    error_message = "All public_alb_ingress_security_group_ids must be valid security group IDs starting with 'sg-'."
  }
}

variable "public_alb_access_logs_enabled" {
  type        = bool
  description = "Enable access logging for the public ALB."
  default     = true
}

variable "public_alb_access_logs_bucket_arn" {
  type        = string
  description = "The ARN of an existing S3 bucket for public ALB access logs."
  default     = null

  validation {
    condition     = var.public_alb_access_logs_bucket_arn == null || can(regex("^arn:aws:s3:::", var.public_alb_access_logs_bucket_arn))
    error_message = "The public_alb_access_logs_bucket_arn must be a valid S3 bucket ARN."
  }
}

variable "public_alb_web_acl_arn" {
  type        = string
  description = "The ARN of a WAFv2 Web ACL to associate with the public ALB."
  default     = null

  validation {
    condition     = var.public_alb_web_acl_arn == null || can(regex("^arn:aws:wafv2:", var.public_alb_web_acl_arn))
    error_message = "The public_alb_web_acl_arn must be a valid WAFv2 Web ACL ARN."
  }
}

################################################################################
# Private ALB
################################################################################

variable "private_alb_creation_enabled" {
  type        = bool
  description = "Create a shared private (internal) Application Load Balancer that workloads attach to via TargetGroupBinding."
  default     = false
}

variable "private_alb_https_enabled" {
  type        = bool
  description = "Enable HTTPS listener on the private ALB."
  default     = false
}

variable "private_alb_certificate_arns" {
  type        = list(string)
  description = "ACM certificate ARNs for the private ALB HTTPS listener. The first ARN is used as the default certificate; the rest are attached for SNI."
  default     = []

  validation {
    condition     = alltrue([for arn in var.private_alb_certificate_arns : can(regex("^arn:aws:acm:", arn))])
    error_message = "All private_alb_certificate_arns must be valid ACM certificate ARNs."
  }
}

variable "private_alb_ssl_policy" {
  type        = string
  description = "The SSL policy for the private ALB HTTPS listener."
  default     = "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"
}

variable "private_alb_idle_timeout" {
  type        = number
  description = "The idle timeout for the private ALB in seconds."
  default     = 60

  validation {
    condition     = var.private_alb_idle_timeout >= 1 && var.private_alb_idle_timeout <= 4000
    error_message = "The private_alb_idle_timeout must be between 1 and 4000 seconds."
  }
}

variable "private_alb_ingress_cidr_blocks" {
  type        = list(string)
  description = "IPv4 CIDR blocks allowed to access the private ALB."
  default     = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]

  validation {
    condition     = alltrue([for cidr in var.private_alb_ingress_cidr_blocks : can(cidrhost(cidr, 0))])
    error_message = "All private_alb_ingress_cidr_blocks must be valid IPv4 CIDR blocks."
  }
}

variable "private_alb_ingress_ipv6_cidr_blocks" {
  type        = list(string)
  description = "IPv6 CIDR blocks allowed to access the private ALB. Defaults to no IPv6 ingress; RFC1918 has no IPv6 equivalent."
  default     = []
}

variable "private_alb_ingress_security_group_ids" {
  type        = list(string)
  description = "Security group IDs whose members are allowed to access the private ALB. Useful for sources without static CIDRs, such as CloudFront VPC origins."
  default     = []

  validation {
    condition     = alltrue([for sg in var.private_alb_ingress_security_group_ids : can(regex("^sg-", sg))])
    error_message = "All private_alb_ingress_security_group_ids must be valid security group IDs starting with 'sg-'."
  }
}

variable "private_alb_access_logs_enabled" {
  type        = bool
  description = "Enable access logging for the private ALB."
  default     = true
}

variable "private_alb_access_logs_bucket_arn" {
  type        = string
  description = "The ARN of an existing S3 bucket for private ALB access logs."
  default     = null

  validation {
    condition     = var.private_alb_access_logs_bucket_arn == null || can(regex("^arn:aws:s3:::", var.private_alb_access_logs_bucket_arn))
    error_message = "The private_alb_access_logs_bucket_arn must be a valid S3 bucket ARN."
  }
}

################################################################################
# Public NLB
################################################################################

variable "public_nlb_creation_enabled" {
  type        = bool
  description = "Create a shared public (internet-facing) Network Load Balancer that workloads attach to via TargetGroupBinding."
  default     = false
}

variable "public_nlb_cross_zone_load_balancing_enabled" {
  type        = bool
  description = "Enable cross-zone load balancing for the public NLB."
  default     = false
}

variable "public_nlb_security_group_ids" {
  type        = list(string)
  description = "A list of additional security group IDs to attach to the public NLB."
  default     = []

  validation {
    condition     = alltrue([for sg in var.public_nlb_security_group_ids : can(regex("^sg-", sg))])
    error_message = "All public_nlb_security_group_ids must be valid security group IDs starting with 'sg-'."
  }
}

variable "public_nlb_access_logs_enabled" {
  type        = bool
  description = "Enable access logging for the public NLB."
  default     = false
}

variable "public_nlb_access_logs_bucket_arn" {
  type        = string
  description = "The ARN of an existing S3 bucket for public NLB access logs."
  default     = null

  validation {
    condition     = var.public_nlb_access_logs_bucket_arn == null || can(regex("^arn:aws:s3:::", var.public_nlb_access_logs_bucket_arn))
    error_message = "The public_nlb_access_logs_bucket_arn must be a valid S3 bucket ARN."
  }
}

variable "public_nlb_elastic_ips_enabled" {
  type        = bool
  description = "Enable static IP addresses for the public NLB using Elastic IPs."
  default     = false
}

variable "public_nlb_elastic_ip_allocation_ids" {
  type        = list(string)
  description = "A list of Elastic IP allocation IDs for the public NLB, one per subnet."
  default     = []

  validation {
    condition     = alltrue([for eip in var.public_nlb_elastic_ip_allocation_ids : can(regex("^eipalloc-", eip))])
    error_message = "All public_nlb_elastic_ip_allocation_ids must be valid Elastic IP allocation IDs starting with 'eipalloc-'."
  }
}

################################################################################
# Private NLB
################################################################################

variable "private_nlb_creation_enabled" {
  type        = bool
  description = "Create a shared private (internal) Network Load Balancer that workloads attach to via TargetGroupBinding."
  default     = false
}

variable "private_nlb_cross_zone_load_balancing_enabled" {
  type        = bool
  description = "Enable cross-zone load balancing for the private NLB."
  default     = false
}

variable "private_nlb_security_group_ids" {
  type        = list(string)
  description = "A list of additional security group IDs to attach to the private NLB."
  default     = []

  validation {
    condition     = alltrue([for sg in var.private_nlb_security_group_ids : can(regex("^sg-", sg))])
    error_message = "All private_nlb_security_group_ids must be valid security group IDs starting with 'sg-'."
  }
}

variable "private_nlb_access_logs_enabled" {
  type        = bool
  description = "Enable access logging for the private NLB."
  default     = false
}

variable "private_nlb_access_logs_bucket_arn" {
  type        = string
  description = "The ARN of an existing S3 bucket for private NLB access logs."
  default     = null

  validation {
    condition     = var.private_nlb_access_logs_bucket_arn == null || can(regex("^arn:aws:s3:::", var.private_nlb_access_logs_bucket_arn))
    error_message = "The private_nlb_access_logs_bucket_arn must be a valid S3 bucket ARN."
  }
}

variable "karpenter_default_node_pool" {
  type = object({
    capacity_types       = optional(list(string), ["on-demand", "spot"])
    instance_categories  = optional(list(string), ["c", "m", "r"])
    architectures        = optional(list(string), ["amd64"])
    cpu_limit            = optional(number, 100)
    expire_after         = optional(string, "720h")
    consolidation_policy = optional(string, "WhenEmptyOrUnderutilized")
    consolidate_after    = optional(string, "15m")
    root_volume_size     = optional(string, "20Gi")
    root_volume_type     = optional(string, "gp3")
    ebs_kms_key_arn      = optional(string)
    # 8 GiB keeps the add-on stores off nodes they would run out of memory on.
    min_instance_memory_mib = optional(number, 8192)
  })
  description = "Settings for the default NodePool: allowed capacity types (on-demand/spot), EC2 instance categories, CPU architectures, total vCPU limit, node expiry, how eagerly Karpenter consolidates, the smallest instance memory it may launch (MiB, 0 for no floor), and the root volume Karpenter nodes launch with. Root volumes are always encrypted; ebs_kms_key_arn swaps the AWS-managed key for a customer-managed one."
  default     = {}

  validation {
    condition     = var.karpenter_default_node_pool.min_instance_memory_mib >= 0
    error_message = "The karpenter_default_node_pool.min_instance_memory_mib must be zero or a positive number of MiB."
  }

  validation {
    condition     = var.karpenter_default_node_pool.ebs_kms_key_arn == null || can(regex("^arn:aws[a-zA-Z-]*:kms:", var.karpenter_default_node_pool.ebs_kms_key_arn))
    error_message = "The karpenter_default_node_pool.ebs_kms_key_arn must be a KMS key ARN when set."
  }

  validation {
    condition     = contains(["WhenEmpty", "WhenEmptyOrUnderutilized"], var.karpenter_default_node_pool.consolidation_policy)
    error_message = "The karpenter_default_node_pool.consolidation_policy must be WhenEmpty or WhenEmptyOrUnderutilized."
  }

  validation {
    condition     = can(regex("^[0-9]+(s|m|h)$", var.karpenter_default_node_pool.consolidate_after))
    error_message = "The karpenter_default_node_pool.consolidate_after must be a duration like '30s', '15m' or '1h'."
  }

  validation {
    condition     = alltrue([for t in var.karpenter_default_node_pool.capacity_types : contains(["on-demand", "spot"], t)])
    error_message = "The karpenter_default_node_pool.capacity_types entries must be 'on-demand' or 'spot'."
  }

  validation {
    condition     = alltrue([for a in var.karpenter_default_node_pool.architectures : contains(["amd64", "arm64"], a)])
    error_message = "The karpenter_default_node_pool.architectures entries must be 'amd64' or 'arm64'."
  }
}

################################################################################
# Ravion Operator
################################################################################

variable "ravion_operator_enabled" {
  type        = bool
  description = "Install the Ravion Operator: mint the cluster's WorkOS M2M credential through the Ravion provider, write it into a Kubernetes Secret (and mirror it into AWS Secrets Manager), and install the agent's Helm chart. The provider authenticates with RAVION_BASE_URL/RAVION_API_KEY from the environment, which a Ravion pipeline injects — there is no API token input. Ravion Operator dials Ravion outbound over a single WebSocket and is read-only unless ravion_operator_deploy_enabled, ravion_operator_exec_enabled, or the equivalent chart values are turned on."
  default     = false
  nullable    = false
}

variable "ravion_operator_endpoint" {
  type        = string
  description = "WebSocket endpoint the agent dials. Outbound 443 only, and the single destination a customer's egress policy has to allow. A domain of its own on purpose, so that address need not change when Ravion moves agent connections into their own deployment. Override for staging, a self-hosted control plane, or a local gateway over ws://."
  default     = "wss://websockets.ravion.com/operator/v1/connect"
  nullable    = false

  validation {
    condition     = can(regex("^wss?://", var.ravion_operator_endpoint))
    error_message = "The ravion_operator_endpoint must be a WebSocket URL starting with 'wss://' (or 'ws://' for local testing)."
  }
}

variable "ravion_operator_chart_source" {
  type        = string
  description = "Where the agent's Helm chart comes from. An 'oci://' reference is split into repository and chart name; anything else is treated as a filesystem path to a chart directory, which is how the chart is tested before it is published to ECR Public. Must stay publicly pullable: customer clusters cannot pull from Ravion's private ECR."
  default     = "oci://public.ecr.aws/a8z1i1r2/operator"
  nullable    = false

  validation {
    condition     = length(var.ravion_operator_chart_source) > 0
    error_message = "The ravion_operator_chart_source must not be empty."
  }
}

variable "ravion_operator_chart_version" {
  type        = string
  description = "Operator Helm chart version. For executor Jobs, use the chart_version output from the same Operator publishing run as ravion_operator_execution_image. Inline mode preserves the running image unless an image tag is pinned; Job mode pins coordinators and executors to ravion_operator_execution_image. Null tracks latest and is not allowed in Job mode."
  default     = "0.5.11"

  validation {
    condition     = var.ravion_operator_chart_version == null || can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.ravion_operator_chart_version))
    error_message = "The ravion_operator_chart_version must be a semantic version like '0.2.0' (no leading 'v')."
  }
}

variable "ravion_operator_namespace" {
  type        = string
  description = "Kubernetes namespace the agent and its credential Secret are installed into. Created if it does not exist."
  default     = "ravion-operator"
  nullable    = false

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.ravion_operator_namespace))
    error_message = "The ravion_operator_namespace must be a valid Kubernetes namespace: 1-63 lowercase letters, digits, or hyphens, starting and ending with a letter or digit."
  }
}

variable "ravion_operator_namespaces_creation_enabled" {
  type        = bool
  description = "Create missing observation and deployment namespaces before installing Ravion Operator RBAC. Existing namespaces are reused without adoption. Created namespaces are retained when removed from the configuration or when the add-ons are destroyed. Disable only when namespaces are provisioned separately."
  default     = true
  nullable    = false
}

variable "ravion_operator_namespace_scope" {
  type        = list(string)
  description = "Namespaces the agent may observe. Empty (the default) is the whole cluster. Non-empty renders no observation ClusterRole at all — one namespaced Role and RoleBinding per entry instead — so the restriction is enforced by Kubernetes rather than by the agent. A scoped install can read no nodes and no namespaces, so the node count in fleet health is reported as unknown."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for namespace in var.ravion_operator_namespace_scope : can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", namespace))])
    error_message = "Each ravion_operator_namespace_scope entry must be a valid Kubernetes namespace (1-63 lowercase letters, digits, or hyphens, starting and ending with a letter or digit)."
  }
}

variable "ravion_operator_deploy_enabled" {
  type        = bool
  description = "Let Operator deploy workloads from inside the cluster. By default writes are limited to named namespaces and exclude RBAC and cluster-scoped objects. Explicit ravion_operator_full_management_enabled grants cluster-wide resource management through executor Jobs."
  default     = false
  nullable    = false
}

variable "ravion_operator_deploy_namespaces" {
  type        = list(string)
  description = "Namespaces Operator may deploy into, falling back to ravion_operator_namespace_scope when empty. Required for namespace-scoped deployment. Full management requires both lists empty and grants cluster-wide writes explicitly."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for namespace in var.ravion_operator_deploy_namespaces : can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", namespace))])
    error_message = "Each ravion_operator_deploy_namespaces entry must be a valid Kubernetes namespace (1-63 lowercase letters, digits, or hyphens, starting and ending with a letter or digit)."
  }
}

variable "ravion_operator_exec_enabled" {
  type        = bool
  description = "Grant a separate ClusterRole allowing 'create' on pods/exec, the only way Ravion Operator can run a command inside a container. Off by default, recorded on the agent's credential as well as granted in the cluster, and scoped with ravion_operator_namespace_scope when that is set."
  default     = false
  nullable    = false
}

variable "ravion_operator_self_update_enabled" {
  type        = bool
  description = "Let the control plane roll the agent forward by patching its own Deployment. The only write permission the chart creates by default: a namespaced Role scoped by resourceNames to Ravion Operator's own Deployment. Turning it off pins the agent to whatever this module last applied, and you take on keeping it current — Ravion supports two agent minor versions back."
  default     = true
  nullable    = false
}

variable "ravion_operator_image_tag" {
  type        = string
  description = "Agent image tag to PIN. Leave null (the default): a fresh install then starts at the chart's appVersion and every later apply keeps whatever version the release is running, because the control plane owns the agent version and the chart re-emits the running image on upgrade. Set it only to force a specific agent version onto a cluster: while it is set every apply re-asserts it, a control-plane rollout in between included, and removing it hands the version back to the control plane on the next apply. It is a pin, not a one-off - leave it null unless you mean to hold a cluster at a version."
  default     = null
}

variable "ravion_operator_execution_jobs_enabled" {
  type        = bool
  description = "Run deployments in durable isolated executor Jobs. Requires deployments enabled and a chart with a bundled or overridden digest-pinned image. Self-update stays as configured: the elected coordinator updates itself and pins executor Jobs to the image it runs. Drain inline deployments and remediation before switching modes."
  default     = false
  nullable    = false
}

variable "ravion_operator_execution_image" {
  type        = string
  description = "Optional Operator image override pinned by sha256 digest. Empty uses the verified image bundled in the selected published chart. Used by both coordinators and executor Jobs."
  default     = ""
  nullable    = false

  validation {
    condition     = var.ravion_operator_execution_image == "" || can(regex("^[^@\\s]+@sha256:[a-f0-9]{64}$", var.ravion_operator_execution_image))
    error_message = "The ravion_operator_execution_image must be empty or a full image reference pinned by sha256 digest."
  }
}

variable "ravion_operator_execution_max_concurrent" {
  type        = number
  description = "Pins how many releases the Operator deploys at once, installation-wide (1-64). Null lets the Ravion control plane decide and retune it without a module release (currently 12)."
  default     = null

  validation {
    condition     = var.ravion_operator_execution_max_concurrent == null ? true : (var.ravion_operator_execution_max_concurrent >= 1 && var.ravion_operator_execution_max_concurrent <= 64 && floor(var.ravion_operator_execution_max_concurrent) == var.ravion_operator_execution_max_concurrent)
    error_message = "The ravion_operator_execution_max_concurrent must be an integer from 1 to 64."
  }
}

variable "ravion_operator_warm_capacity" {
  type = object({
    enabled  = optional(bool, false)
    replicas = optional(number, 8)
    requests = optional(object({
      cpu               = optional(string, "100m")
      memory            = optional(string, "256Mi")
      ephemeral_storage = optional(string, "1Gi")
    }), {})
    placement = optional(object({
      node_selector = optional(map(string))
      tolerations = optional(list(object({
        key      = string
        operator = string
        value    = string
        effect   = string
      })), [])
      topology_spread_enabled            = optional(bool, false)
      topology_spread_max_skew           = optional(number, 1)
      topology_spread_key                = optional(string, "topology.kubernetes.io/zone")
      topology_spread_when_unsatisfiable = optional(string, "ScheduleAnyway")
    }), {})
  })
  description = "Optional low-priority placeholder pods that make Karpenter provision capacity before deploys need it. Eight default slots are sized for six executor requests plus a 100% surge for the default two-pod web service. They guarantee schedulable capacity only when their placement overlaps those workloads and those workloads have higher priority. A null node_selector places them in the default Karpenter node pool, on On-Demand capacity when the pool offers it, where rollouts surge On-Demand baselines and executor Jobs land; {} places them anywhere. Tune replicas, per-slot requests and placement for actual rollout requirements."
  default     = {}

  validation {
    condition     = var.ravion_operator_warm_capacity.replicas >= 1 && floor(var.ravion_operator_warm_capacity.replicas) == var.ravion_operator_warm_capacity.replicas
    error_message = "The ravion_operator_warm_capacity.replicas must be a positive integer."
  }

  validation {
    condition     = var.ravion_operator_warm_capacity.placement.topology_spread_max_skew >= 1 && floor(var.ravion_operator_warm_capacity.placement.topology_spread_max_skew) == var.ravion_operator_warm_capacity.placement.topology_spread_max_skew
    error_message = "The warm-capacity topology spread max skew must be a positive integer."
  }

  validation {
    condition     = contains(["DoNotSchedule", "ScheduleAnyway"], var.ravion_operator_warm_capacity.placement.topology_spread_when_unsatisfiable)
    error_message = "The warm-capacity topology spread behaviour must be DoNotSchedule or ScheduleAnyway."
  }
}

variable "system_node_count" {
  type        = number
  description = "Nodes guaranteed to exist that Karpenter does not manage: the minimum size of the cluster's system node group. Karpenter's controller and the HA coordinators run only on such nodes, one per node, so their replica counts are capped to it (Karpenter at 2, coordinators at ravion_operator_coordinator_replicas). With a single node, one of each runs without HA instead of a second replica staying Pending and failing Helm upgrades. Null applies no cap."
  default     = null

  validation {
    condition     = var.system_node_count == null || (try(var.system_node_count >= 0 && floor(var.system_node_count) == var.system_node_count, false))
    error_message = "The system_node_count must be a whole number of nodes, or null."
  }
}

variable "system_node_labels" {
  type        = map(string)
  description = "Node labels that identify the system node group (the compute/eks composite labels it role=system). Add-ons prefer these nodes, and HA coordinators placed on distinct nodes are pinned to them. Ignored when system_node_count is 0. Empty sets no preference."
  default     = {}
  nullable    = false
}

variable "addon_placement_enabled" {
  type        = bool
  description = "Require On-Demand capacity for the add-on controllers and stores, prefer the system node group, and tolerate CriticalAddonsOnly, so a Spot reclaim cannot take them down. Disable before supplying your own affinity through the add-on Helm values."
  default     = true
  nullable    = false
}

variable "addon_resilience_enabled" {
  type        = bool
  description = "Give the add-on controllers and stores priority over applications, run the controllers as two replicas behind disruption budgets spread across nodes, size Prometheus for what it uses, keep Karpenter from moving single-replica stores, and let Karpenter replace NotReady nodes. Disable before supplying your own replicas, budgets or priority classes through the add-on Helm values."
  default     = true
  nullable    = false
}

variable "ravion_operator_coordinator_enabled" {
  type        = bool
  description = "Enable elected HA coordinators. Requires executor Jobs and a replica-aware Ravion gateway."
  default     = false
  nullable    = false
}

variable "ravion_operator_coordinator_replicas" {
  type        = number
  description = "Fixed HA coordinator count (1-9), sized the way Karpenter sizes itself: a replica with no eligible node stays Pending until one appears and never keeps a node alive. Defaults to two, matching the system node group. Use 1 on a cluster with a single eligible node, with ravion_operator_coordinator_distinct_nodes_enabled = false when self-update is on. Each coordinator requests 500m CPU and 1Gi memory by default."
  default     = 2
  nullable    = false

  validation {
    condition     = var.ravion_operator_coordinator_replicas >= 1 && var.ravion_operator_coordinator_replicas <= 9 && floor(var.ravion_operator_coordinator_replicas) == var.ravion_operator_coordinator_replicas
    error_message = "The ravion_operator_coordinator_replicas must be an integer from 1 to 9."
  }
}

variable "ravion_operator_coordinator_distinct_nodes_enabled" {
  type        = bool
  description = "Place HA coordinators as Karpenter places itself: one per node, spread across zones, tolerating CriticalAddonsOnly, at system-cluster-critical priority and never on a Karpenter-provisioned node, so a coordinator can never hold an autoscaled node hostage. Needs a node group Karpenter does not manage, such as the system node group. Disable before supplying custom affinity through Helm values."
  default     = true
  nullable    = false
}

variable "ravion_operator_full_management_enabled" {
  type        = bool
  description = "Grant explicit wildcard Kubernetes RBAC for all resources, including CRDs, RBAC, namespaces and custom resources. Requires executor Jobs, empty observation/deployment namespace lists and one retained mutation lane. Drain existing ownership before changing this scope."
  default     = false
  nullable    = false
}

variable "ravion_operator_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the Ravion Operator chart values (later entries win). The route to values this module does not surface directly, e.g. portForward.enabled, helmInventory.enabled, redaction.extraPatterns, image.repository, resources, or tolerations."
  default     = []
  nullable    = false
}

variable "ravion_operator_project_id" {
  type        = string
  description = "Ravion project this cluster belongs to, recorded on the agent when its credential is minted. Optional; the cluster identity alone is enough."
  default     = null
}

variable "ravion_operator_environment_id" {
  type        = string
  description = "Ravion environment this cluster belongs to, recorded on the agent when its credential is minted. Optional."
  default     = null
}

variable "ravion_operator_aws_account_record_id" {
  type        = string
  description = "Ravion AWS account record the cluster lives in, recorded on the agent when its credential is minted. This is the Ravion record id (awsact_...), not the 12-digit AWS account number. Optional."
  default     = null
}

################################################################################
# Workload metrics (Amazon Managed Prometheus)
################################################################################

variable "amp_workspace_id" {
  type        = string
  description = "Existing Amazon Managed Prometheus workspace to write into (ws-...). When null, the module creates one for this cluster. Bring your own to share a workspace between clusters, or to write into a workspace in another region."
  default     = null

  validation {
    condition     = var.amp_workspace_id == null || can(regex("^ws-[0-9a-fA-F-]+$", var.amp_workspace_id))
    error_message = "The amp_workspace_id must be an AMP workspace id like 'ws-12345678-abcd-1234-abcd-123456789012'."
  }
}

variable "amp_region" {
  type        = string
  description = "Region the AMP workspace lives in. When null, the cluster's region is used. Set this for clusters in regions where AMP is unavailable: remote write works cross-region, at the cost of inter-region data transfer."
  default     = null
}

variable "amp_alias" {
  type        = string
  description = "Alias for the created AMP workspace. When null, 'ravion-<cluster_name>' is used. Ignored when amp_workspace_id is set."
  default     = null

  validation {
    condition     = var.amp_alias == null || can(regex("^[0-9A-Za-z][-._0-9A-Za-z]{0,99}$", var.amp_alias))
    error_message = "The amp_alias must be 1-100 characters of alphanumerics, hyphens, dots, or underscores."
  }
}

variable "metrics_namespace" {
  type        = string
  description = "Kubernetes namespace the metrics components (kube-state-metrics, OpenTelemetry collector) are installed into. When null, Ravion Operator's namespace is used, so Ravion's in-cluster components share one namespace. Created if it does not exist."
  default     = null
}

variable "scrape_interval_seconds" {
  type        = number
  description = "How often the collector scrapes each target. Sample count - and therefore AMP cost - scales inversely with this, so lengthening it is the first cost lever."
  default     = 60
  nullable    = false

  validation {
    condition     = var.scrape_interval_seconds >= 15 && var.scrape_interval_seconds <= 300
    error_message = "The scrape_interval_seconds must be between 15 and 300."
  }
}

variable "metrics_additional_allowlist" {
  type        = list(string)
  description = "Extra metric-name regexes appended to the curated allow-list on every scrape job. Anything not matched by the base list or by these is dropped before it enters collector memory, so this is the only way to widen what reaches AMP. Entries are alternation branches in a fully anchored regex - 'my_app_.*', not '.*my_app.*'."
  default     = []
  nullable    = false
}

variable "otel_collector_chart_version" {
  type        = string
  description = "Version of the community opentelemetry-collector Helm chart used to run the collector."
  default     = "0.173.1"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.otel_collector_chart_version))
    error_message = "The otel_collector_chart_version must be a semantic version like '0.173.1' (no leading 'v')."
  }
}

variable "otel_collector_image_repository" {
  type        = string
  description = "Metrics collector image. When null the module chooses: the AWS Distro for OpenTelemetry (public.ecr.aws/aws-observability/aws-otel-collector) for an AMP-only or CloudWatch-only selection, and the upstream contrib distribution when a vendor provider is selected, because the AWS Distro does not ship the datadog exporter or the basicauth extension. Point this at a private mirror if the cluster cannot reach the registry."
  default     = null
}

variable "otel_collector_image_tag" {
  type        = string
  description = "Tag of the metrics collector image. When null it follows the image the module chose: v0.50.0 for the AWS Distro, otel_contrib_image_tag for contrib."
  default     = null
}

variable "otel_collector_command_name" {
  type        = string
  description = "Binary the metrics collector container runs, as the chart's command.name (it renders '/<name>'). When null it follows the chosen image: 'awscollector' for the AWS Distro, 'otelcol-contrib' for contrib."
  default     = null
}

variable "otel_collector_service_account" {
  type        = string
  description = "Service account the collector runs as. The Pod Identity association binds the AMP remote-write role to this name, so the chart and the association are driven from this single value."
  default     = "ravion-otel-collector"
  nullable    = false
}

variable "otel_collector_resources" {
  type = object({
    cpu_request    = optional(string, "100m")
    memory_request = optional(string, "256Mi")
    cpu_limit      = optional(string)
    memory_limit   = optional(string, "512Mi")
  })
  description = "Resource requests and limits for the collector pod. A memory limit is set by default because the collector's memory_limiter processor sizes itself as a percentage of the container limit - with no limit it would measure against the whole node. Null limits are omitted."
  default     = {}
  nullable    = false
}

variable "otel_collector_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the opentelemetry-collector chart values, after the values this module derives (later entries win). The route to tolerations, node selectors, extra scrape jobs, or a second exporter."
  default     = []
  nullable    = false
}

variable "kube_state_metrics_enabled" {
  type        = bool
  description = "Install kube-state-metrics alongside the collector. It is the source of every kube_* series in the allow-list (replica counts, restart reasons, pod phase, node conditions), so turning it off leaves only cAdvisor and kubelet metrics. Only takes effect when metrics_enabled is true."
  default     = true
  nullable    = false
}

variable "kube_state_metrics_chart_version" {
  type        = string
  description = "Version of the prometheus-community/kube-state-metrics Helm chart to install."
  default     = "8.5.0"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.kube_state_metrics_chart_version))
    error_message = "The kube_state_metrics_chart_version must be a semantic version like '8.5.0' (no leading 'v')."
  }
}

variable "kube_state_metrics_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the kube-state-metrics chart values (later entries win), e.g. a narrowed 'collectors' list or a private image registry."
  default     = []
  nullable    = false
}

################################################################################
# Grafana read access
################################################################################

variable "grafana_role_creation_enabled" {
  type        = bool
  description = "Create an IAM role that Amazon Managed Grafana can assume to read this cluster's telemetry: query access to the AMP workspace and read access to the Container Insights log groups. No Grafana workspace is created - provisioning one requires IAM Identity Center wiring that belongs at the organization level, not in a cluster module."
  default     = false
  nullable    = false
}

variable "grafana_source_account_id" {
  type        = string
  description = "AWS account whose Grafana workspaces may assume the read role, enforced with an aws:SourceAccount condition. When null, this account is used. Set it to the account that hosts the Grafana workspace when that differs from the cluster's account."
  default     = null

  validation {
    condition     = var.grafana_source_account_id == null || can(regex("^[0-9]{12}$", var.grafana_source_account_id))
    error_message = "The grafana_source_account_id must be a 12-digit AWS account id."
  }
}

################################################################################
# Workload logs (Loki on S3)
################################################################################

variable "loki_s3_bucket_name" {
  type        = string
  description = "Existing S3 bucket to store log chunks and the index in. When null, the module creates 'ravion-loki-<cluster>-<account>'. Bring your own to control naming, encryption, or lifecycle policy yourself - the module then manages neither the bucket nor its retention."
  default     = null
}

variable "log_retention_days" {
  type        = number
  description = "How long logs are queryable. Enforced by Loki's compactor, which deletes chunks whose retention has expired; the created bucket additionally carries a lifecycle expiration a week later as a backstop for anything the compactor orphans. Defaults to a year, like every other log the EKS modules keep."
  default     = 365
  nullable    = false

  validation {
    condition     = var.log_retention_days >= 1 && var.log_retention_days <= 3650
    error_message = "The log_retention_days must be between 1 and 3650."
  }
}

variable "logs_namespace" {
  type        = string
  description = "Kubernetes namespace Loki and Alloy are installed into. When null, Ravion Operator's namespace is used, so Ravion's in-cluster components share one namespace. Created if it does not exist."
  default     = null
}

variable "loki_chart_version" {
  type        = string
  description = "Version of the grafana/loki Helm chart to install."
  default     = "7.3.0"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.loki_chart_version))
    error_message = "The loki_chart_version must be a semantic version like '7.3.0' (no leading 'v')."
  }
}

variable "loki_service_account" {
  type        = string
  description = "Service account Loki runs as. The Pod Identity association binds the S3 role to this name, so the chart and the association are driven from this single value."
  default     = "ravion-loki"
  nullable    = false
}

variable "loki_resources" {
  type = object({
    cpu_request    = optional(string, "200m")
    memory_request = optional(string, "512Mi")
    cpu_limit      = optional(string)
    memory_limit   = optional(string, "1Gi")
  })
  description = "Resource requests and limits for the Loki pod. Sized for a small cluster in single-binary mode; raise the memory limit before raising anything else, because query fan-out over many streams is what pushes Loki over. Null limits are omitted. GOMEMLIMIT is set to 90% of the memory limit Loki ends up with, including one set in loki_helm_values, when it is in Mi or Gi."
  default     = {}
  nullable    = false
}

variable "loki_persistence_enabled" {
  type        = bool
  description = "Give Loki a PersistentVolumeClaim for its write-ahead log and index cache, so a restart loses no logs. Null (the default) turns it on whenever the module's gp3 StorageClass exists (ebs_csi_driver_enabled), and off otherwise, since a PVC with no StorageClass never binds. With it off, chunks still land in S3; what is lost on a restart is the few minutes of logs not yet flushed. Switching an existing Loki recreates its StatefulSet (the pod keeps running until the new one replaces it)."
  default     = null
}

variable "prometheus_replicas" {
  type        = number
  description = "Prometheus server replicas when Thanos is on (metrics_prometheus.s3_storage_enabled). Each receives every sample and has its own volume, so one can fail, restart or move while the other serves; Thanos merges their copies. Each replica costs prometheus_resources. Without Thanos, readers query Prometheus directly and a single replica runs. Changing an existing single Prometheus to more than one replaces its Deployment with a StatefulSet, losing once the samples not yet in an uploaded block, roughly the last one to three hours."
  default     = 2
  nullable    = false

  validation {
    condition     = var.prometheus_replicas >= 1 && var.prometheus_replicas <= 3 && floor(var.prometheus_replicas) == var.prometheus_replicas
    error_message = "The prometheus_replicas must be a whole number from 1 to 3."
  }
}

variable "addon_stateful_node_pool_enabled" {
  type        = bool
  description = "Run Prometheus, Loki, Tempo and the Thanos compactor on a dedicated Karpenter NodePool of On-Demand nodes with at least 16 GiB, tainted so nothing else lands there. Needs Karpenter with its default NodePool and addon_placement_enabled; ignored otherwise."
  default     = true
  nullable    = false
}

variable "addon_stateful_node_pool_expire_after" {
  type        = string
  description = "Age at which Karpenter replaces a stateful add-on node, as integer segments with s, m or h (such as 720h), or Never. Never keeps the stores in place until their AMI or NodePool template changes, the node is emptied, or AWS retires it; every replacement moves a store and replays its write-ahead log."
  default     = "Never"
  nullable    = false

  validation {
    condition     = can(regex("^(([0-9]+(s|m|h))+|Never)$", var.addon_stateful_node_pool_expire_after))
    error_message = "The addon_stateful_node_pool_expire_after must be integer segments with s, m or h, such as 720h or 1h30m, or Never."
  }
}

variable "addon_stateful_node_pool_termination_grace_period" {
  type        = string
  description = "Longest a stateful add-on node may take to drain once it starts deleting, as integer segments with s, m or h. The stores block eviction with karpenter.sh/do-not-disrupt; past this Karpenter deletes them anyway, and it starts drifted nodes' drains while they run. Null waits for them indefinitely, so a deleting node and its replacement both keep running and the stuck deletion holds the pool's disruption budget."
  default     = "1h"

  validation {
    condition     = var.addon_stateful_node_pool_termination_grace_period == null || can(regex("^([0-9]+(s|m|h))+$", var.addon_stateful_node_pool_termination_grace_period))
    error_message = "The addon_stateful_node_pool_termination_grace_period must be integer segments with s, m or h, such as 1h or 30m, or null."
  }
}

variable "loki_persistence_size" {
  type        = string
  description = "Size of Loki's local working volume, which holds the write-ahead log, the compactor's working directory, and the index cache - not the logs themselves, which are in S3. Becomes the PersistentVolumeClaim size when loki_persistence_enabled is true, and the emptyDir size limit when it is false."
  default     = "10Gi"
  nullable    = false
}

variable "loki_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the grafana/loki chart values, after the values this module derives (later entries win). The route to simple-scalable mode, caches, tolerations, or a private image registry."
  default     = []
  nullable    = false
}

variable "alloy_chart_version" {
  type        = string
  description = "Version of the grafana/alloy Helm chart to install."
  default     = "1.12.1"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.alloy_chart_version))
    error_message = "The alloy_chart_version must be a semantic version like '1.12.1' (no leading 'v')."
  }
}

variable "alloy_resources" {
  type = object({
    cpu_request    = optional(string, "100m")
    memory_request = optional(string, "128Mi")
    cpu_limit      = optional(string)
    memory_limit   = optional(string, "512Mi")
  })
  description = "Resource requests and limits for each Alloy pod. It runs on every node, so this is multiplied by the node count - the defaults are deliberately small. Null limits are omitted."
  default     = {}
  nullable    = false
}

variable "alloy_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the grafana/alloy chart values, after the values this module derives (later entries win). The route to tolerations, node selectors, or extra Alloy components."
  default     = []
  nullable    = false
}

################################################################################
# In-cluster Grafana
################################################################################

variable "grafana_enabled" {
  type        = bool
  description = "Install Grafana in the cluster with data sources for the selected Loki, Prometheus/Thanos, Tempo and AMP stores. Without grafana_access it has no ingress: use a port-forward. Amazon Managed Grafana cannot reach these private stores without additional networking."
  default     = false
  nullable    = false
}

variable "grafana_chart_version" {
  type        = string
  description = "Version of the grafana Helm chart to install, from the grafana-community repository - the maintained home of this chart since Grafana Labs deprecated their copy in January 2026."
  default     = "13.2.5"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.grafana_chart_version))
    error_message = "The grafana_chart_version must be a semantic version like '13.2.5' (no leading 'v')."
  }
}

variable "grafana_namespace" {
  type        = string
  description = "Kubernetes namespace Grafana is installed into. When null, Ravion Operator's namespace is used. Created if it does not exist."
  default     = null
}

variable "grafana_service_account" {
  type        = string
  description = "Service account Grafana runs as. The Pod Identity association binds the Amazon Managed Prometheus read role to this name, so Grafana's SigV4 datasource signs with credentials it never stores."
  default     = "ravion-grafana"
  nullable    = false
}

variable "grafana_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the grafana/grafana chart values, after the values this module derives (later entries win). The route to an admin password from an existing secret, plugins, or a different volume size."
  default     = []
  nullable    = false
}

variable "grafana_resources" {
  type = object({
    cpu_request    = optional(string, "100m")
    memory_request = optional(string, "256Mi")
    memory_limit   = optional(string, "512Mi")
  })
  description = "Requests and memory limit for the Grafana pod. Raise the memory for many dashboards or alert rules: Grafana evaluates alert rules itself. Applied only when addon_resilience_enabled is true."
  default     = {}
  nullable    = false
}

variable "grafana_access" {
  type = object({
    enabled                 = optional(bool, false)
    method                  = optional(string, "load_balancer")
    load_balancer           = optional(string, "private")
    listener_rule_priority  = optional(number)
    ingress_class_name      = optional(string)
    ingress_annotations     = optional(map(string), {})
    ingress_tls_secret_name = optional(string)
    hostname                = optional(string)
  })
  description = "Serve the in-cluster Grafana over HTTPS at hostname. method is load_balancer (the default) or ingress. load_balancer routes hostname on a shared ALB's HTTPS listener: load_balancer is private (the default: the internal ALB, reachable from the VPC and networks connected to it, such as a VPN or a Tailscale subnet router) or public (the internet-facing ALB), and a null listener_rule_priority lets AWS assign one. ingress gives Grafana a Kubernetes Ingress for hostname with TLS, served by the controller of ingress_class_name (the cluster's default IngressClass when null), such as tailscale to put Grafana on a tailnet; ingress_annotations and ingress_tls_secret_name are passed to it as they are. Install that controller before turning this on: the AWS Load Balancer Controller, which this module runs alongside any shared load balancer, refuses an Ingress whose IngressClass does not exist yet. DNS is not managed: point hostname at the chosen ALB's DNS name (public_alb_dns_name or private_alb_dns_name), or at what the ingress controller serves it on. Who can sign in is grafana_auth_providers."
  default     = {}
  nullable    = false

  validation {
    condition     = contains(["load_balancer", "ingress"], var.grafana_access.method)
    error_message = "The grafana_access.method must be load_balancer or ingress."
  }

  validation {
    condition     = contains(["public", "private"], var.grafana_access.load_balancer)
    error_message = "The grafana_access.load_balancer must be public or private."
  }
}

variable "grafana_default_role" {
  type        = string
  description = "The Grafana role an account gets the first time it signs in through an OAuth provider (users.auto_assign_org_role): Viewer, Editor or Admin."
  default     = "Viewer"
  nullable    = false

  validation {
    condition     = contains(["Viewer", "Editor", "Admin"], var.grafana_default_role)
    error_message = "The grafana_default_role must be Viewer, Editor or Admin."
  }
}

variable "grafana_auth_providers" {
  type = list(object({
    provider              = string
    name                  = optional(string)
    client_id             = optional(string)
    client_secret_arn     = optional(string)
    tenant_id             = optional(string)
    url                   = optional(string)
    auth_url              = optional(string)
    token_url             = optional(string)
    api_url               = optional(string)
    scopes                = optional(string)
    allowed_domains       = optional(list(string), [])
    allowed_groups        = optional(list(string), [])
    allowed_organizations = optional(list(string), [])
    team_ids              = optional(list(string), [])
    role_attribute_path   = optional(string)
    settings              = optional(map(string), {})
  }))
  description = <<-EOT
    How people sign in to the in-cluster Grafana, one entry per provider. provider is basic or one of Grafana's own OAuth providers: google, github, gitlab, azuread (Microsoft Entra ID), okta, generic_oauth.
    - basic is username and password for Grafana's local users, including the generated admin, and takes no other field. Without it, Grafana has no login form and accepts no password, HTTP basic auth included.
    - Each OAuth entry becomes Grafana's [auth.<provider>] section under Grafana's own key names.
    - client_id and client_secret_arn (a Secrets Manager ARN, read through External Secrets) give the provider its client. Leave either out when grafana_secrets gives it as GF_AUTH_<PROVIDER>_CLIENT_ID or GF_AUTH_<PROVIDER>_CLIENT_SECRET.
    - azuread needs tenant_id. okta needs url (the org URL). gitlab takes url for a self-managed GitLab (null uses gitlab.com). generic_oauth needs auth_url and token_url, and takes name (the button label), api_url and scopes.
    - allowed_domains, allowed_groups, allowed_organizations and team_ids restrict who can sign in. Google, GitHub and gitlab.com need one, since anyone with an account there could otherwise sign in.
    - role_attribute_path maps the provider's user info to a Grafana role.
    - settings passes any other key of the section through verbatim.
  EOT
  default     = [{ provider = "basic" }]
  nullable    = false

  validation {
    condition     = alltrue([for entry in var.grafana_auth_providers : contains(["basic", "google", "github", "gitlab", "azuread", "okta", "generic_oauth"], entry.provider)])
    error_message = "Each grafana_auth_providers entry's provider must be one of: basic, google, github, gitlab, azuread, okta, generic_oauth."
  }

  validation {
    condition = alltrue([
      for entry in var.grafana_auth_providers : entry.provider != "basic" || (
        alltrue([for value in [entry.name, entry.client_id, entry.client_secret_arn, entry.tenant_id, entry.url, entry.auth_url, entry.token_url, entry.api_url, entry.scopes, entry.role_attribute_path] : try(trimspace(value), "") == ""]) &&
        alltrue([for values in [entry.allowed_domains, entry.allowed_groups, entry.allowed_organizations, entry.team_ids] : length(values) == 0]) &&
        length(entry.settings) == 0
      )
    ])
    error_message = "The basic grafana_auth_providers entry is username and password and takes only provider: clients, endpoints, scopes, restrictions, role mapping and settings belong to OAuth providers."
  }

  validation {
    condition     = length(distinct([for entry in var.grafana_auth_providers : entry.provider])) == length(var.grafana_auth_providers)
    error_message = "Each provider can appear in grafana_auth_providers once: Grafana has one [auth.<provider>] section per provider."
  }
}

variable "grafana_environment_variables" {
  type = list(object({
    name  = string
    value = string
  }))
  description = "Plain environment variables for the in-cluster Grafana, as an EKS workload's environment_variables: {name, value} objects. Grafana reads any setting from GF_<SECTION>_<KEY>, and expands $__env{NAME} in every setting."
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for variable in var.grafana_environment_variables : trimspace(variable.name) != ""])
    error_message = "Each grafana_environment_variables entry needs a name."
  }

  validation {
    condition     = length(distinct([for variable in var.grafana_environment_variables : variable.name])) == length(var.grafana_environment_variables)
    error_message = "Each grafana_environment_variables entry must name a distinct environment variable."
  }
}

variable "grafana_secrets" {
  type = list(object({
    name       = string
    value_from = string
  }))
  description = "Secret environment variables for the in-cluster Grafana, as an EKS workload's secrets: {name, value_from} objects. value_from is a full Secrets Manager or SSM Parameter Store ARN, and a Secrets Manager ARN may end in ECS's :<json key>:<version stage>:<version id> to read one key of a JSON secret. External Secrets reads each one inside the cluster, so none is ever a Helm value. GF_AUTH_<PROVIDER>_CLIENT_ID and GF_AUTH_<PROVIDER>_CLIENT_SECRET give a sign-in provider its client."
  default     = []
  nullable    = false

  # The name is the environment variable and the key in the Kubernetes Secret,
  # under the rule the EKS workload charts hold a secret's name to.
  validation {
    condition     = alltrue([for secret in var.grafana_secrets : can(regex("^[A-Za-z_][A-Za-z0-9_.-]*$", secret.name))])
    error_message = "Each grafana_secrets name must be an environment variable name: letters, digits, underscores, dots and dashes, starting with a letter or an underscore."
  }

  validation {
    condition     = length(distinct([for secret in var.grafana_secrets : secret.name])) == length(var.grafana_secrets)
    error_message = "Each grafana_secrets entry must name a distinct environment variable."
  }

  validation {
    condition = alltrue([
      for secret in var.grafana_secrets :
      can(regex("^arn:[^:]+:secretsmanager:[^:]+:[0-9]+:secret:[^:]+(:[^:]*){0,3}$", trimspace(secret.value_from))) ||
      can(regex("^arn:[^:]+:ssm:[^:]+:[0-9]+:parameter/[^:]+$", trimspace(secret.value_from)))
    ])
    error_message = "Each grafana_secrets value_from must be a full Secrets Manager or SSM Parameter Store ARN. A Secrets Manager ARN may end in :<json key>:<version stage>:<version id> to read one key of a JSON secret, as in arn:aws:secretsmanager:us-east-1:123456789012:secret:app-AbCdEf:password::."
  }
}

################################################################################
# Observability providers
#
# One multi-select per signal. Loki, Prometheus with Thanos, and Tempo on S3
# are the defaults: a fresh instance gets Ravion's full Logs and Metrics
# experience with no configuration, and nothing CloudWatch is ever installed as
# a side effect. Every other destination — including CloudWatch — is a member of
# these lists and nothing more.
#
# Rendering providers form a FALLBACK CHAIN in the dashboard, never a merge:
# logs loki -> cloudwatch, metrics amp -> prometheus -> cloudwatch. Ship-only
# providers stack freely; the collectors fan out to all of them at once.
################################################################################

variable "logs_providers" {
  type        = list(string)
  description = "Where container logs go. Any combination of: loki (in-cluster store on S3, renders in Ravion), cloudwatch (CloudWatch Logs, renders in Ravion), grafana_cloud, datadog, new_relic, opensearch, splunk, otlp. An empty list turns logs off entirely — no collector, no store."
  default     = ["loki"]
  nullable    = false

  validation {
    condition = alltrue([
      for provider in var.logs_providers :
      contains(["loki", "cloudwatch", "grafana_cloud", "datadog", "new_relic", "opensearch", "splunk", "otlp"], provider)
    ])
    error_message = "Each logs_providers entry must be one of: loki, cloudwatch, grafana_cloud, datadog, new_relic, opensearch, splunk, otlp."
  }
}

variable "metrics_providers" {
  type        = list(string)
  description = "Where workload metrics go. Any combination of: amp (Amazon Managed Prometheus, renders in Ravion), prometheus (in-cluster Prometheus with Thanos, renders through Ravion Operator), mimir (in-cluster Grafana Mimir for large clusters, renders through Ravion Operator), cloudwatch (Container Insights, renders in Ravion), grafana_cloud, datadog, new_relic, otlp. An empty list turns metrics off entirely."
  default     = ["prometheus"]
  nullable    = false

  validation {
    condition = alltrue([
      for provider in var.metrics_providers :
      contains(["amp", "prometheus", "mimir", "cloudwatch", "grafana_cloud", "datadog", "new_relic", "otlp"], provider)
    ])
    error_message = "Each metrics_providers entry must be one of: amp, prometheus, mimir, cloudwatch, grafana_cloud, datadog, new_relic, otlp."
  }
}

variable "traces_destinations" {
  # A list of objects rather than list(object(...)): a list's elements must
  # convert to one type, and the Tempo card's free-form helm_values never shares
  # one with the other cards' (null, or {}), so the form's cards would be refused.
  # The validations below take the place of the object type.
  type        = any
  description = <<-EOT
    Where workload traces go, one entry per destination. A non-empty list runs the OpenTelemetry collector with an OTLP receiver (gRPC on 4317, HTTP on 4318) at an in-cluster Service, whether or not metrics are on. While metrics are on, the receiver also takes workload OTLP metrics into metrics_providers, without the scrape allow-list. The receiver authenticates no sender: any pod that reaches its Service can send spans under any service name, so every workload in the cluster is trusted with the trace data.
    - tempo: Tempo in the cluster. retention_days (30); storage_backend s3 (the default: s3_bucket_name, or a created bucket) or local (Tempo's own volume, a single replica only, with no AWS access; switching an existing Tempo to local deletes the bucket the module created, and its traces); persistence_enabled puts the volume on a PersistentVolumeClaim (needs a StorageClass, ebs_csi_driver_enabled), persistence_size is its size or the emptyDir's limit (10Gi), and storage_class its StorageClass (managed gp3, or the cluster default when EBS CSI is off); metrics_generator_enabled writes service graphs and span metrics to the in-cluster Prometheus or, without it, AMP; chart_version (3.1.0); cpu_request, memory_request and memory_limit size the pod (blank for tempo_resources); helm_values, any other chart values as an object.
    - xray: AWS X-Ray, in region (the cluster's when null).
    - grafana_cloud: the stack's OTLP endpoint (url), instance id (user) and a Secrets Manager ARN holding a token with traces:write.
    - datadog: site and a Secrets Manager ARN holding the API key.
    - new_relic: new_relic_region (us or eu) and a Secrets Manager ARN holding the license key.
    - otlp: any OTLP/HTTP traces receiver (endpoint), and optionally a Secrets Manager ARN holding an Authorization header value.
    A vendor that is also a logs or metrics destination uses that signal's site, region and secret.
  EOT
  default     = [{ destination = "tempo" }]
  nullable    = false

  validation {
    condition     = can(concat(var.traces_destinations, [])) && alltrue([for entry in var.traces_destinations : can(keys(entry)) && can(tostring(entry.destination))])
    error_message = "traces_destinations must be a list of objects, each with a destination."
  }

  validation {
    condition     = alltrue([for entry in var.traces_destinations : contains(["xray", "tempo", "grafana_cloud", "datadog", "new_relic", "otlp"], try(entry.destination, ""))])
    error_message = "Each traces_destinations entry's destination must be one of: xray, tempo, grafana_cloud, datadog, new_relic, otlp."
  }

  validation {
    condition     = length(distinct([for entry in var.traces_destinations : try(entry.destination, "")])) == length(var.traces_destinations)
    error_message = "Each destination can appear in traces_destinations once."
  }

  validation {
    condition = alltrue([for entry in var.traces_destinations : length(setsubtract(try(keys(entry), []), [
      "destination",
      "retention_days", "storage_backend", "s3_bucket_name", "persistence_enabled", "persistence_size",
      "metrics_generator_enabled", "storage_class", "chart_version", "helm_values",
      "cpu_request", "memory_request", "memory_limit",
      "region",
      "url", "user", "token_secret_arn",
      "site", "api_key_secret_arn",
      "new_relic_region", "license_key_secret_arn",
      "endpoint", "headers_secret_arn",
    ])) == 0])
    error_message = "A traces_destinations entry has a field no destination takes. The fields are listed in the variable's description."
  }

  validation {
    condition     = alltrue([for entry in var.traces_destinations : try(entry.retention_days, null) == null || try(entry.retention_days >= 1, false)])
    error_message = "A tempo destination's retention_days must be at least 1."
  }

  validation {
    condition     = alltrue([for entry in var.traces_destinations : contains(["", "s3", "local"], try(trimspace(entry.storage_backend), ""))])
    error_message = "A tempo destination's storage_backend must be s3 or local."
  }

  validation {
    condition     = alltrue([for entry in var.traces_destinations : try(entry.helm_values, null) == null || can(keys(entry.helm_values))])
    error_message = "A tempo destination's helm_values must be an object of chart values."
  }
}

variable "tempo_service_account" {
  type        = string
  description = "Service account Tempo runs as. The Pod Identity association binds the S3 role to this name, so the chart and the association are driven from this single value."
  default     = "ravion-tempo"
  nullable    = false
}

variable "tempo_resources" {
  type = object({
    cpu_request    = optional(string, "200m")
    memory_request = optional(string, "512Mi")
    cpu_limit      = optional(string)
    memory_limit   = optional(string, "2Gi")
  })
  description = "Resource requests and limits for the Tempo pod. Sized for a small cluster in monolithic mode. Null limits are omitted. The tempo destination's cpu_request, memory_request and memory_limit take precedence. GOMEMLIMIT is set to 90% of the memory limit Tempo ends up with, including one set in chart values, when it is in Mi or Gi."
  default     = {}
  nullable    = false
}

variable "tempo_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the grafana-community/tempo chart values, after the values this module derives and the tempo destination's helm_values (later entries win)."
  default     = []
  nullable    = false
}

variable "thanos_image" {
  type        = string
  description = "Pinned Thanos image used by the Prometheus sidecar, Query, Store Gateway, and Compactor."
  default     = "quay.io/thanos/thanos:v0.42.4"
  nullable    = false

  validation {
    condition     = length(trimspace(var.thanos_image)) > 0
    error_message = "thanos_image must not be empty."
  }
}

variable "thanos_helm_values" {
  type        = list(string)
  description = "Extra YAML documents for the local Thanos chart, including query/store/compactor resources and placement (later entries win). Compactor must remain a singleton for its bucket."
  default     = []
  nullable    = false
}

variable "otlp_collector_helm_values" {
  type        = list(string)
  description = "Extra YAML documents for the OTLP collector that receives workload traces and metrics: resources, replicas, placement, processors (later entries win)."
  default     = []
  nullable    = false
}

variable "observability_namespace" {
  type        = string
  description = "Kubernetes namespace the collectors, kube-state-metrics, the log store and the materialized vendor credentials are installed into. When null, Ravion Operator's namespace is used, so Ravion's in-cluster components share one namespace — and, importantly, Loki keeps the Service URL the control plane already defaults to. Created if it does not exist."
  default     = null
}

variable "logs_excluded_namespaces" {
  type        = list(string)
  description = "Namespaces no log collector reads from. Applies to every logs provider: Alloy drops them at discovery, the OpenTelemetry collector never opens their files. Ravion's own namespace is excluded by default so the collectors do not tail themselves into a loop; Ravion Operator's executor pods, whose stdout is a deploy's log, are the one exception Alloy keeps."
  default     = ["kube-system", "kube-node-lease", "amazon-cloudwatch", "ravion-operator", "ravion-beacon"]
  nullable    = false
}

################################################################################
# Per-provider settings
#
# One object per provider. Only the objects whose provider is selected are read,
# so passing them all is free. Every field is optional: where a field has an
# older flat variable (log_retention_days, loki_s3_bucket_name, amp_workspace_id,
# amp_region, cloudwatch_observability_addon_version), the object wins and the
# flat variable is the fallback.
#
# Vendor credentials are ALWAYS Secrets Manager ARNs, never values: the External
# Secrets Operator materializes them into Kubernetes Secrets in the collector's
# namespace, so nothing sensitive passes through Ravion, Helm values, or release
# history. Selecting a vendor provider therefore requires eso_enabled.
################################################################################

variable "logs_loki" {
  type = object({
    retention_days      = optional(number)
    s3_bucket_name      = optional(string)
    persistence_enabled = optional(bool)
    persistence_size    = optional(string)
  })
  description = "In-cluster Loki settings: how long logs stay queryable, an existing bucket to store chunks in, and the local working volume. Falls back to log_retention_days / loki_s3_bucket_name / loki_persistence_* when a field is null."
  default     = {}
  nullable    = false
}

variable "logs_cloudwatch" {
  type = object({
    retention_days = optional(number)
    log_group_name = optional(string)
  })
  description = "CloudWatch Logs settings. The default log group is /ravion/eks/<cluster>, one stream per pod named <namespace>/<pod>/<container>."
  default     = {}
  nullable    = false
}

variable "logs_grafana_cloud" {
  type = object({
    url              = optional(string)
    user             = optional(string)
    token_secret_arn = optional(string)
    stack_url        = optional(string)
  })
  description = "Grafana Cloud Logs: the Loki push URL, the numeric user/tenant id, a Secrets Manager ARN holding the access token, and (optionally) the stack URL used to build the 'Open in Grafana' link. Alloy writes here with basic auth, alongside any other loki-family destination."
  default     = {}
  nullable    = false
}

variable "logs_datadog" {
  type = object({
    site               = optional(string)
    api_key_secret_arn = optional(string)
  })
  description = "Datadog logs: the site (datadoghq.com, datadoghq.eu, ...) and a Secrets Manager ARN holding the API key. Shared with metrics_datadog when both signals pick Datadog."
  default     = {}
  nullable    = false
}

variable "logs_new_relic" {
  type = object({
    region                 = optional(string)
    license_key_secret_arn = optional(string)
  })
  description = "New Relic logs: region (us or eu, deciding the OTLP endpoint) and a Secrets Manager ARN holding the license key."
  default     = {}
  nullable    = false
}



variable "logs_opensearch" {
  type = object({
    endpoint     = optional(string)
    index_prefix = optional(string)
  })
  description = "Amazon OpenSearch Service: the domain endpoint (https://...) and the index prefix. Requests are signed with SigV4 from the collector's Pod Identity role, so the domain's access policy or its fine-grained role mapping has to name logs_opensearch_role_arn - the module cannot do that from outside the domain."
  default     = {}
  nullable    = false
}

variable "logs_splunk" {
  type = object({
    hec_url              = optional(string)
    hec_token_secret_arn = optional(string)
    index                = optional(string)
  })
  description = "Splunk HTTP Event Collector: the HEC URL, a Secrets Manager ARN holding the token, and the target index."
  default     = {}
  nullable    = false
}

variable "logs_otlp" {
  type = object({
    endpoint           = optional(string)
    headers_secret_arn = optional(string)
  })
  description = "Any OTLP/HTTP log receiver: the endpoint, and optionally a Secrets Manager ARN holding the value of an Authorization header the collector sends with every request."
  default     = {}
  nullable    = false
}

variable "metrics_amp" {
  type = object({
    workspace_id = optional(string)
    region       = optional(string)
    alias        = optional(string)
  })
  description = "Amazon Managed Prometheus: an existing workspace to write into, the region it lives in, and the alias for a created one. Falls back to amp_workspace_id / amp_region / amp_alias."
  default     = {}
  nullable    = false
}

variable "metrics_cloudwatch" {
  type = object({
    enhanced_observability_enabled = optional(bool)
    application_signals_enabled    = optional(bool)
    application_signals_namespaces = optional(list(string))
    addon_version                  = optional(string)
    addon_configuration_values     = optional(string)
  })
  description = "CloudWatch Container Insights. Application Signals auto-instrumentation is OFF unless application_signals_enabled is true: with it on, the add-on's Auto-Monitor webhook injects the AWS OpenTelemetry agent into workloads and restarts their pods, which is exactly the behaviour that used to be silently on. Falls back to cloudwatch_observability_addon_version / cloudwatch_observability_addon_configuration_values."
  default     = {}
  nullable    = false
}


variable "metrics_prometheus" {
  type = object({
    retention_days     = optional(number)
    storage_size       = optional(string)
    storage_class      = optional(string)
    endpoint           = optional(string)
    s3_storage_enabled = optional(bool)
    s3_bucket_name     = optional(string)
    s3_retention_days  = optional(number)
  })
  description = "In-cluster Prometheus: local retention (15 days), working volume (50Gi), and Thanos S3 storage (enabled, 365-day retention). Set endpoint to use an existing remote-write receiver and skip all managed Prometheus/Thanos resources. storage_class defaults to managed gp3 or the cluster default. Existing buckets must be dedicated, in the cluster region, and allow the generated Pod Identity roles; customer-managed KMS grants are not provisioned."
  default     = {}
  nullable    = false

  validation {
    condition     = var.metrics_prometheus.retention_days == null ? true : var.metrics_prometheus.retention_days >= 1 && floor(var.metrics_prometheus.retention_days) == var.metrics_prometheus.retention_days
    error_message = "metrics_prometheus.retention_days must be a positive whole number of days."
  }

  validation {
    condition     = var.metrics_prometheus.s3_retention_days == null ? true : var.metrics_prometheus.s3_retention_days >= 1 && floor(var.metrics_prometheus.s3_retention_days) == var.metrics_prometheus.s3_retention_days
    error_message = "metrics_prometheus.s3_retention_days must be a positive whole number of days."
  }

  validation {
    condition     = try(trimspace(var.metrics_prometheus.endpoint), "") == "" || can(regex("^https?://[^/]+", trimspace(var.metrics_prometheus.endpoint)))
    error_message = "metrics_prometheus.endpoint must be an HTTP or HTTPS base URL."
  }

  validation {
    condition     = try(trimspace(var.metrics_prometheus.s3_bucket_name), "") == "" || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", trimspace(var.metrics_prometheus.s3_bucket_name)))
    error_message = "metrics_prometheus.s3_bucket_name must be a valid 3-63 character lowercase S3 bucket name, or null or blank to create one."
  }

  validation {
    condition     = try(trimspace(var.metrics_prometheus.storage_size), "") == "" || can(regex("^[1-9][0-9]*(Mi|Gi|Ti)$", trimspace(var.metrics_prometheus.storage_size)))
    error_message = "metrics_prometheus.storage_size must be a positive volume size such as 50Gi."
  }
}

variable "metrics_mimir" {
  type = object({
    retention_days = optional(number)
    s3_bucket_name = optional(string)
    storage_class  = optional(string)
    zones          = optional(list(string))
  })
  description = "In-cluster Grafana Mimir, for clusters that outgrow one Prometheus: three copies of every sample, history in S3 (365-day retention), storage_class for its volumes (managed gp3 or the cluster default). zones names three or more availability zones to keep a copy of every sample in each, adding Grafana's rollout-operator; empty keeps copies on separate nodes, spread across zones where it can. An existing bucket must be dedicated, in the cluster region, and allow the generated Pod Identity role."
  default     = {}
  nullable    = false

  validation {
    condition     = var.metrics_mimir.retention_days == null ? true : var.metrics_mimir.retention_days >= 1 && floor(var.metrics_mimir.retention_days) == var.metrics_mimir.retention_days
    error_message = "metrics_mimir.retention_days must be a positive whole number of days."
  }

  validation {
    condition     = try(trimspace(var.metrics_mimir.s3_bucket_name), "") == "" || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", trimspace(var.metrics_mimir.s3_bucket_name)))
    error_message = "metrics_mimir.s3_bucket_name must be a valid 3-63 character lowercase S3 bucket name, or null or blank to create one."
  }

  validation {
    condition     = length(coalesce(var.metrics_mimir.zones, [])) == 0 || length(distinct(coalesce(var.metrics_mimir.zones, []))) >= 3
    error_message = "metrics_mimir.zones must name at least three distinct availability zones, or none: each zone holds one of the three copies of every sample."
  }
}

variable "metrics_grafana_cloud" {
  type = object({
    url              = optional(string)
    user             = optional(string)
    token_secret_arn = optional(string)
    stack_url        = optional(string)
  })
  description = "Grafana Cloud Metrics: the Prometheus remote-write URL, the numeric instance/user id, a Secrets Manager ARN holding the token, and (optionally) the stack URL for the 'Open in Grafana' link."
  default     = {}
  nullable    = false
}

variable "metrics_datadog" {
  type = object({
    site               = optional(string)
    api_key_secret_arn = optional(string)
  })
  description = "Datadog metrics: the site and a Secrets Manager ARN holding the API key. Shared with logs_datadog when both signals pick Datadog."
  default     = {}
  nullable    = false
}

variable "metrics_new_relic" {
  type = object({
    region                 = optional(string)
    license_key_secret_arn = optional(string)
  })
  description = "New Relic metrics: region (us or eu) and a Secrets Manager ARN holding the license key."
  default     = {}
  nullable    = false
}

variable "metrics_otlp" {
  type = object({
    endpoint           = optional(string)
    headers_secret_arn = optional(string)
  })
  description = "Any OTLP/HTTP metrics receiver: the endpoint, and optionally a Secrets Manager ARN holding the value of an Authorization header."
  default     = {}
  nullable    = false
}

################################################################################
# Log collector (OpenTelemetry)
#
# The second log collector, next to Alloy. Alloy carries the loki-family
# destinations because the dashboard's label contract is written against it;
# this one carries every other log destination, with one exporter per selected
# provider on a single pipeline.
################################################################################

variable "otel_logs_collector_service_account" {
  type        = string
  description = "Service account the log collector runs as. The Pod Identity association that lets it write to CloudWatch Logs or sign OpenSearch requests binds to this name."
  default     = "ravion-otel-logs-collector"
  nullable    = false
}

variable "otel_logs_collector_resources" {
  type = object({
    cpu_request    = optional(string, "100m")
    memory_request = optional(string, "128Mi")
    cpu_limit      = optional(string)
    memory_limit   = optional(string, "512Mi")
  })
  description = "Resource requests and limits for each log collector pod. It runs on every node, so this is multiplied by the node count. A memory limit is set by default because the collector's memory_limiter processor sizes itself as a percentage of the container limit."
  default     = {}
  nullable    = false
}

variable "otel_logs_collector_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the opentelemetry-collector chart values for the log collector (later entries win)."
  default     = []
  nullable    = false
}

variable "otel_contrib_image_repository" {
  type        = string
  description = "Image for collectors that need vendor exporters (datadog, splunk_hec, opensearch, awscloudwatchlogs). The AWS Distro does not ship them, so the log collector — and the metrics collector, when a vendor provider is selected — runs the upstream contrib distribution instead."
  default     = "docker.io/otel/opentelemetry-collector-contrib"
  nullable    = false
}

variable "otel_contrib_image_tag" {
  type        = string
  description = "Tag of the contrib collector image."
  default     = "0.161.0"
  nullable    = false
}

variable "otel_contrib_command_name" {
  type        = string
  description = "Binary the contrib collector container runs, as the chart's command.name (it renders '/<name>')."
  default     = "otelcol-contrib"
  nullable    = false
}



################################################################################
# In-cluster Prometheus
################################################################################

variable "prometheus_chart_version" {
  type        = string
  description = "Version of the prometheus-community/prometheus Helm chart installed for the in-cluster prometheus provider."
  default     = "29.33.0"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.prometheus_chart_version))
    error_message = "The prometheus_chart_version must be a semantic version like '29.33.0' (no leading 'v')."
  }
}

variable "prometheus_resources" {
  type = object({
    requests = object({ cpu = string, memory = string })
    limits   = object({ memory = string })
  })
  description = "CPU and memory for the Prometheus server container. Karpenter sizes the server's node from the request, so it must cover the working set, including WAL replay after a restart. Keep the memory request equal to the limit: the kubelet evicts pods using more than their request first, and Prometheus sets its Go memory limit from the container limit. Applied when addon_resilience_enabled is true."
  default = {
    requests = { cpu = "500m", memory = "10Gi" }
    limits   = { memory = "10Gi" }
  }
  nullable = false
}

variable "prometheus_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the prometheus chart values, after the values this module derives (later entries win). The route to alerting rules, extra scrape jobs, or a private image registry."
  default     = []
  nullable    = false
}

################################################################################
# In-cluster Mimir
################################################################################

variable "mimir_chart_version" {
  type        = string
  description = "Version of the grafana/mimir-distributed Helm chart installed for the mimir metrics provider. Needs Kubernetes 1.32 or later."
  default     = "6.2.0"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+", var.mimir_chart_version))
    error_message = "The mimir_chart_version must be a semantic version like '6.2.0' (no leading 'v')."
  }
}

variable "mimir_ingester_resources" {
  type = object({
    requests = object({ cpu = string, memory = string })
    limits   = object({ memory = string })
  })
  description = "CPU and memory for each Mimir ingester, which hold recent samples in memory: every series is held by three of them, at roughly 5-8KiB per active series. Keep the memory request equal to the limit, so the kubelet never evicts an ingester first under memory pressure. The memory limit, in Mi or Gi, also sets when an ingester compacts early to drop series from pods that have gone: half the limit at 8KiB a series. So does GOMEMLIMIT, at 90% of the limit. Applied, and early compaction turned on, only when addon_resilience_enabled is true."
  default = {
    requests = { cpu = "1", memory = "6Gi" }
    limits   = { memory = "6Gi" }
  }
  nullable = false
}

variable "mimir_ingester_replicas" {
  type        = number
  description = "Number of Mimir ingesters. Every series is written to three of them, so more ingesters each hold a smaller share of the series and need less memory. At least 3, each on its own node."
  default     = 3
  nullable    = false

  validation {
    condition     = var.mimir_ingester_replicas >= 3 && floor(var.mimir_ingester_replicas) == var.mimir_ingester_replicas
    error_message = "mimir_ingester_replicas must be a whole number of at least 3."
  }
}

variable "mimir_ingester_max_series" {
  type        = number
  description = "In-memory series one Mimir ingester holds before it refuses new ones, so a burst of new series is rejected (and retried by the collectors) instead of running every ingester out of memory at once. 0 is no limit, as in Mimir."
  default     = 0
  nullable    = false

  validation {
    condition     = var.mimir_ingester_max_series >= 0 && floor(var.mimir_ingester_max_series) == var.mimir_ingester_max_series
    error_message = "mimir_ingester_max_series must be a whole number, 0 for no limit."
  }
}

variable "mimir_store_gateway_resources" {
  type = object({
    requests = object({ cpu = string, memory = string })
    limits   = object({ memory = string })
  })
  description = "CPU and memory for each of the three Mimir store-gateways, which serve history from S3. GOMEMLIMIT is set to 90% of the memory limit they end up with, including one set in mimir_helm_values, when it is in Mi or Gi; the chart's own default is the memory request, where a heap that outgrows it collects garbage continuously and burns CPU. Applied only when addon_resilience_enabled is true."
  default = {
    requests = { cpu = "500m", memory = "2Gi" }
    limits   = { memory = "3Gi" }
  }
  nullable = false
}

variable "mimir_helm_values" {
  type        = list(string)
  description = "Extra YAML documents merged into the mimir-distributed chart values, after the values this module derives (later entries win). The route to caches, other per-component resources, or a private image registry."
  default     = []
  nullable    = false
}

variable "mimir_helm_timeout_seconds" {
  type        = number
  description = "Seconds an apply waits for the Mimir release to become ready. Ingesters restart one at a time, each replaying its WAL (about two minutes), so raise it with mimir_ingester_replicas: about 300 seconds per ingester plus headroom. Kubernetes keeps rolling after a timeout, but the apply fails."
  default     = 1200
  nullable    = false

  validation {
    condition     = var.mimir_helm_timeout_seconds >= 300 && var.mimir_helm_timeout_seconds <= 3600 && floor(var.mimir_helm_timeout_seconds) == var.mimir_helm_timeout_seconds
    error_message = "mimir_helm_timeout_seconds must be a whole number of seconds between 300 and 3600."
  }
}

variable "karpenter_interruption_queue_alarm_creation_enabled" {
  type        = bool
  description = "Create a CloudWatch message-age alarm for the Karpenter interruption queue."
  default     = true
  nullable    = false
}

variable "karpenter_interruption_queue_alarm_age_threshold_seconds" {
  type        = number
  description = "Maximum oldest-message age in seconds before entering ALARM; evaluated over one 60-second period."
  default     = 60
  nullable    = false

  validation {
    condition     = var.karpenter_interruption_queue_alarm_age_threshold_seconds > 0 && floor(var.karpenter_interruption_queue_alarm_age_threshold_seconds) == var.karpenter_interruption_queue_alarm_age_threshold_seconds
    error_message = "The threshold must be a positive whole number of seconds."
  }
}

variable "karpenter_interruption_queue_alarm_actions" {
  type        = list(string)
  description = "Action ARNs invoked when the interruption queue enters ALARM. Empty disables direct actions."
  default     = []
  nullable    = false

  validation {
    condition     = length(var.karpenter_interruption_queue_alarm_actions) <= 5 && alltrue([for arn in var.karpenter_interruption_queue_alarm_actions : can(regex("^arn:", arn))])
    error_message = "Specify at most five action ARNs."
  }
}

variable "karpenter_interruption_queue_alarm_ok_actions" {
  type        = list(string)
  description = "Action ARNs invoked when the interruption queue returns to OK. Empty disables direct recovery actions."
  default     = []
  nullable    = false

  validation {
    condition     = length(var.karpenter_interruption_queue_alarm_ok_actions) <= 5 && alltrue([for arn in var.karpenter_interruption_queue_alarm_ok_actions : can(regex("^arn:", arn))])
    error_message = "Specify at most five action ARNs."
  }
}

################################################################################
# Ravion-managed domains (optional)
################################################################################

variable "use_ravion_managed_domains" {
  type        = bool
  description = "Allocate a Ravion-managed wildcard domain for the cluster and serve its certificate from the selected shared ALB's existing HTTPS listener. Requires exactly one HTTPS-enabled ALB."
  default     = false
}

variable "ravion_cluster_name" {
  type        = string
  description = "Free-form name leaf for the cluster's Ravion wildcard domain (becomes <name>-<hash>.<ravion-apex>). Defaults to the module instance given id, then to name."
  default     = null
}

variable "module_instance_given_id" {
  type        = string
  description = "The module instance's user-facing given id (injected by the runner as TF_VAR_module_instance_given_id). Used as the default leaf for the Ravion wildcard domain."
  default     = null
}

variable "module_instance_id" {
  type        = string
  description = "The Ravion module instance id (minst_*) that owns this cluster's Ravion-managed certificate. Injected by the runner as TF_VAR_module_instance_id inside a stack run; set it explicitly for external/API-key runs. Required when use_ravion_managed_domains = true."
  default     = null
}

variable "ravion_aws_account_id" {
  type        = string
  description = "Ravion AwsAccount row id (aws_*) the wildcard ACM cert is issued in. Required when use_ravion_managed_domains = true."
  default     = null
}

variable "ravion_aws_region" {
  type        = string
  description = "AWS region the cluster wildcard cert lives in. Defaults to the module region."
  default     = null
}

################################################################################
# Progressive Delivery (Kubernetes Gateway API + Argo Rollouts)
################################################################################

variable "gateway_api_enabled" {
  type        = bool
  description = "Install Kubernetes Gateway API standard CRDs, enable ALBGatewayAPI on AWS Load Balancer Controller v3, and provision shared public/private Gateway resources."
  default     = false
}

variable "gateway_api_namespace" {
  type        = string
  description = "Kubernetes namespace for shared Gateway API Gateway and LoadBalancerConfiguration resources."
  default     = "eks-gateway"

  validation {
    condition     = length(trimspace(var.gateway_api_namespace)) > 0
    error_message = "The gateway_api_namespace must not be empty."
  }
}

variable "gateway_api_cluster_domain_routing_enabled" {
  type        = bool
  description = "Route the cluster's Ravion-managed wildcard domain (*.<apex>) to the Gateway-managed ALB instead of the Terraform-managed shared ALB. Keep false while legacy services still depend on the Terraform ALB, then enable once the Gateway ALB is provisioned."
  default     = false
}

variable "argo_rollouts_enabled" {
  type        = bool
  description = "Install Argo Rollouts with the Gateway API traffic router plugin for blue/green, canary, and linear progressive delivery."
  default     = false
}

variable "argo_rollouts_namespace" {
  type        = string
  description = "Kubernetes namespace where Argo Rollouts is installed."
  default     = "argo-rollouts"

  validation {
    condition     = length(trimspace(var.argo_rollouts_namespace)) > 0
    error_message = "The argo_rollouts_namespace must not be empty."
  }
}

variable "argo_rollouts_chart_version" {
  type        = string
  description = "Helm chart version for argo-rollouts from https://argoproj.github.io/argo-helm."
  default     = "2.39.5"
}

variable "argo_rollouts_gateway_api_plugin_image" {
  type        = string
  description = "Container image used by the Argo Rollouts init container to provide the Gateway API traffic router plugin binary."
  default     = "ghcr.io/argoproj-labs/rollouts-plugin-trafficrouter-gatewayapi:v0.5.0"
}

variable "argo_rollouts_helm_values" {
  type        = list(string)
  description = "Additional YAML values documents passed to the argo-rollouts Helm release."
  default     = []
}
