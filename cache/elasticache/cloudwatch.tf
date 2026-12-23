################################################################################
# CloudWatch Alarms
################################################################################

resource "aws_cloudwatch_metric_alarm" "cpu_utilization" {
  count = local.create_cloudwatch_alarms ? 1 : 0

  alarm_name          = "${var.name}-elasticache-cpu-utilization"
  alarm_description   = "ElastiCache CPU utilization for ${var.name}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.cloudwatch_alarm_evaluation_periods
  metric_name         = "CPUUtilization"
  namespace           = "AWS/ElastiCache"
  period              = var.cloudwatch_alarm_period
  statistic           = "Average"
  threshold           = var.cloudwatch_alarm_cpu_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    CacheClusterId = local.cloudwatch_dimension_value
  }

  alarm_actions = var.cloudwatch_alarm_actions
  ok_actions    = var.cloudwatch_ok_actions

  tags = local.tags
}

# Redis and Valkey run commands on one main thread, so on a multi-core node that
# thread can be saturated while CPUUtilization still looks healthy. Every node
# gets an alarm because a failover can make any of them the primary.
resource "aws_cloudwatch_metric_alarm" "engine_cpu_utilization" {
  count = local.create_engine_cpu_alarms ? local.expected_node_count : 0

  alarm_name          = "${var.name}-elasticache-engine-cpu-utilization-${format("%03d", count.index + 1)}"
  alarm_description   = "ElastiCache engine CPU utilization for ${var.name}, node ${count.index + 1} of ${local.expected_node_count}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.cloudwatch_alarm_engine_cpu_evaluation_periods
  metric_name         = "EngineCPUUtilization"
  namespace           = "AWS/ElastiCache"
  period              = var.cloudwatch_alarm_engine_cpu_period
  statistic           = "Average"
  threshold           = var.cloudwatch_alarm_engine_cpu_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    # element() wraps around, so a group with fewer nodes than configured
    # (num_cache_clusters is ignored after creation) still plans.
    CacheClusterId = element(local.replication_group_node_ids, count.index)
  }

  alarm_actions = var.cloudwatch_alarm_actions
  ok_actions    = var.cloudwatch_ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "database_memory_usage" {
  count = local.create_cloudwatch_alarms && local.is_redis_compatible ? 1 : 0

  alarm_name          = "${var.name}-elasticache-memory-usage"
  alarm_description   = "ElastiCache database memory usage for ${var.name}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.cloudwatch_alarm_evaluation_periods
  metric_name         = "DatabaseMemoryUsagePercentage"
  namespace           = "AWS/ElastiCache"
  period              = var.cloudwatch_alarm_period
  statistic           = "Average"
  threshold           = var.cloudwatch_alarm_memory_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    CacheClusterId = local.cloudwatch_dimension_value
  }

  alarm_actions = var.cloudwatch_alarm_actions
  ok_actions    = var.cloudwatch_ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "current_connections" {
  count = local.create_cloudwatch_alarms ? 1 : 0

  alarm_name          = "${var.name}-elasticache-current-connections"
  alarm_description   = "ElastiCache current connections for ${var.name}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.cloudwatch_alarm_evaluation_periods
  metric_name         = "CurrConnections"
  namespace           = "AWS/ElastiCache"
  period              = var.cloudwatch_alarm_period
  statistic           = "Average"
  threshold           = var.cloudwatch_alarm_connections_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    CacheClusterId = local.cloudwatch_dimension_value
  }

  alarm_actions = var.cloudwatch_alarm_actions
  ok_actions    = var.cloudwatch_ok_actions

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "evictions" {
  count = local.create_cloudwatch_alarms ? 1 : 0

  alarm_name          = "${var.name}-elasticache-evictions"
  alarm_description   = "ElastiCache evictions for ${var.name}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.cloudwatch_alarm_evaluation_periods
  metric_name         = "Evictions"
  namespace           = "AWS/ElastiCache"
  period              = var.cloudwatch_alarm_period
  statistic           = "Sum"
  threshold           = var.cloudwatch_alarm_evictions_threshold
  treat_missing_data  = "notBreaching"

  dimensions = {
    CacheClusterId = local.cloudwatch_dimension_value
  }

  alarm_actions = var.cloudwatch_alarm_actions
  ok_actions    = var.cloudwatch_ok_actions

  tags = local.tags
}
