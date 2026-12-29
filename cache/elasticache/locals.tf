locals {
  region = coalesce(var.region, data.aws_region.current.region)
}

################################################################################
# Local Values
################################################################################

locals {
  # Tags
  default_tags = {
    ManagedBy = "terraform"
    Module    = "cache/elasticache"
  }
  tags = merge(local.default_tags, var.tags)

  # Engine detection
  is_redis     = var.engine == "redis"
  is_valkey    = var.engine == "valkey"
  is_memcached = var.engine == "memcached"

  # Redis and Valkey share the same resource types
  is_redis_compatible = local.is_redis || local.is_valkey

  # Engine version
  engine_version = var.engine_minor_version != null && var.engine_minor_version != "" ? "${var.engine_major_version}.${var.engine_minor_version}" : var.engine_major_version

  # Resource creation flags
  is_serverless            = var.serverless_enabled && local.is_redis_compatible
  create_replication_group = local.is_redis_compatible && !local.is_serverless
  create_cluster           = local.is_memcached
  create_serverless_cache  = local.is_serverless

  # Security group
  create_security_group = var.security_group_creation_enabled
  security_group_id     = local.create_security_group ? module.security_group[0].security_group_id : var.security_group_id

  # Port defaults
  default_port = local.is_memcached ? 11211 : 6379
  port         = coalesce(var.port, local.default_port)

  # Parameter group family detection
  # If not provided, derive from engine and version
  default_parameter_group_family = local.is_redis ? (
    "redis${var.engine_major_version}"
    ) : local.is_valkey ? (
    "valkey${var.engine_major_version}"
    ) : (
    "memcached${var.engine_major_version}"
  )
  parameter_group_family = coalesce(var.parameter_group_family, local.default_parameter_group_family)
  parameter_group_name   = "elasticache-${var.name}"

  # Cluster mode
  cluster_mode_enabled = var.cluster_mode_enabled && local.is_redis_compatible && !local.is_serverless

  # Determine the number of replicas
  # For non-cluster mode Redis/Valkey, replicas_per_node_group is used
  # For Memcached, num_cache_nodes is the total number of nodes
  num_cache_clusters = local.is_redis_compatible && !local.is_serverless ? (
    local.cluster_mode_enabled ? null : var.replicas_per_node_group + 1
  ) : null

  # Automatic failover requires at least one replica
  automatic_failover_enabled = var.automatic_failover_enabled && local.is_redis_compatible && !local.is_serverless && (
    local.cluster_mode_enabled || var.replicas_per_node_group >= 1
  )

  # Multi-AZ requires automatic failover
  multi_az_enabled = var.multi_az_enabled && local.automatic_failover_enabled

  # CloudWatch alarm creation
  create_cloudwatch_alarms = var.cloudwatch_alarms_creation_enabled && !local.is_serverless

  # EngineCPUUtilization exists only for provisioned Redis and Valkey nodes
  create_engine_cpu_alarms = local.create_cloudwatch_alarms && var.cloudwatch_alarm_engine_cpu_enabled && local.create_replication_group

  # Node count from the inputs, because count must be known at plan time
  expected_node_count = (var.replicas_per_node_group + 1) * (local.cluster_mode_enabled ? var.num_node_groups : 1)

  # Sorted so each alarm keeps watching the same node
  replication_group_node_ids = local.create_replication_group ? sort(aws_elasticache_replication_group.this[0].member_clusters) : []

  # Resource identifier for CloudWatch (used in dimensions)
  cloudwatch_dimension_value = local.create_replication_group ? tolist(aws_elasticache_replication_group.this[0].member_clusters)[0] : (
    local.create_cluster ? aws_elasticache_cluster.this[0].cluster_id : null
  )

  # Primary connection endpoint (host) used to build the connection string
  connection_host = local.create_replication_group ? (
    local.cluster_mode_enabled ? aws_elasticache_replication_group.this[0].configuration_endpoint_address : aws_elasticache_replication_group.this[0].primary_endpoint_address
    ) : local.create_cluster ? aws_elasticache_cluster.this[0].cluster_address : (
    local.create_serverless_cache ? aws_elasticache_serverless_cache.this[0].endpoint[0].address : null
  )

  # URI scheme: rediss:// for TLS Redis/Valkey, redis:// for plaintext, memcached:// for Memcached.
  # Serverless Redis/Valkey always uses TLS.
  connection_scheme = local.is_memcached ? "memcached" : (
    (local.is_serverless || var.transit_encryption_enabled) ? "rediss" : "redis"
  )

  # Auth token handling — generate_auth_token takes effect only when the user did not
  # supply one, and only for Redis/Valkey with transit encryption (serverless always has TLS).
  generate_auth_token = (
    var.auth_token_enabled
    && local.is_redis_compatible
    && var.auth_token == null
    && (var.transit_encryption_enabled || local.is_serverless)
  )
  effective_auth_token = var.auth_token != null ? var.auth_token : (
    local.generate_auth_token ? random_password.auth_token[0].result : null
  )

  # Auth token segment (only applies to Redis/Valkey when a token is set)
  connection_auth_segment = local.effective_auth_token != null ? ":${local.effective_auth_token}@" : ""

  # Full connection string. connection_host is always set when one of the three
  # resources is created (invariant enforced by the engine-based count flags).
  connection_string = "${local.connection_scheme}://${local.connection_auth_segment}${local.connection_host}:${local.port}"

  # A secret is created when explicitly enabled OR when a secret_name is provided.
  create_secret = var.secret_creation_enabled || var.secret_name != null
  secret_name   = coalesce(var.secret_name, "${var.name}/connection-string")
}
