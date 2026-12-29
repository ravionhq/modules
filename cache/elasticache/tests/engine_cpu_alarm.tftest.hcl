mock_provider "aws" {
  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_region.current
    values = {
      id     = "us-east-1"
      region = "us-east-1"
    }
  }

  override_data {
    target = data.aws_vpc.this
    values = {
      cidr_block = "10.0.0.0/16"
    }
  }

  override_resource {
    target = aws_elasticache_serverless_cache.this
    values = {
      endpoint = [{ address = "my-redis.serverless.example.com", port = 6379 }]
    }
  }

  override_resource {
    target = aws_elasticache_replication_group.this
    values = {
      # Out of order: the module must sort them.
      member_clusters = ["my-redis-002", "my-redis-001"]
    }
  }
}

mock_provider "random" {}

variables {
  name                               = "my-redis"
  engine                             = "redis"
  engine_major_version               = "7"
  engine_minor_version               = "1"
  vpc_id                             = "vpc-12345678"
  subnet_ids                         = ["subnet-11111111", "subnet-22222222"]
  security_group_creation_enabled    = false
  security_group_id                  = "sg-12345678"
  secret_creation_enabled            = false
  auth_token_enabled                 = false
  replicas_per_node_group            = 1
  cloudwatch_alarms_creation_enabled = true
}

run "off_by_default" {
  command = apply

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.engine_cpu_utilization) == 0
    error_message = "Existing users must not get an engine CPU alarm unless they opt in."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.cpu_utilization) == 1
    error_message = "The existing CPU alarm must stay."
  }

  assert {
    condition     = toset(keys(output.cloudwatch_alarm_arns)) == toset(["cpu_utilization", "current_connections", "evictions", "memory_usage"])
    error_message = "Existing users must see no output change unless they opt in."
  }
}

run "needs_the_main_alarm_switch" {
  command = plan

  variables {
    cloudwatch_alarms_creation_enabled  = false
    cloudwatch_alarm_engine_cpu_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.engine_cpu_utilization) == 0
    error_message = "cloudwatch_alarms_creation_enabled = false must turn off every alarm."
  }
}

run "covers_every_node_with_its_own_window" {
  command = apply

  variables {
    cloudwatch_alarm_engine_cpu_enabled            = true
    cloudwatch_alarm_engine_cpu_threshold          = 85
    cloudwatch_alarm_engine_cpu_period             = 60
    cloudwatch_alarm_engine_cpu_evaluation_periods = 2
    cloudwatch_alarm_period                        = 300
    cloudwatch_alarm_evaluation_periods            = 4
    cloudwatch_alarm_actions                       = ["arn:aws:sns:us-east-1:123456789012:alerts"]
  }

  assert {
    condition     = [for a in aws_cloudwatch_metric_alarm.engine_cpu_utilization : a.dimensions.CacheClusterId] == ["my-redis-001", "my-redis-002"]
    error_message = "Every node must have an engine CPU alarm, so a failover keeps the primary watched."
  }

  assert {
    condition     = length(distinct(aws_cloudwatch_metric_alarm.engine_cpu_utilization[*].alarm_name)) == 2
    error_message = "Alarm names must be unique, or one alarm overwrites the other."
  }

  assert {
    condition = alltrue([
      for a in aws_cloudwatch_metric_alarm.engine_cpu_utilization :
      a.metric_name == "EngineCPUUtilization" && a.threshold == 85 && a.period == 60 && a.evaluation_periods == 2 &&
      a.alarm_actions == toset(["arn:aws:sns:us-east-1:123456789012:alerts"])
    ])
    error_message = "The engine CPU alarm must use its own threshold, period, and evaluation periods."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.cpu_utilization[0].period == 300 && aws_cloudwatch_metric_alarm.cpu_utilization[0].evaluation_periods == 4
    error_message = "The shared alarm window must still drive the other alarms."
  }

  assert {
    condition = toset(keys(output.cloudwatch_alarm_arns)) == toset([
      "cpu_utilization", "current_connections", "evictions", "memory_usage",
      "engine_cpu_utilization_001", "engine_cpu_utilization_002",
    ])
    error_message = "Every engine CPU alarm ARN must be exported."
  }
}

run "still_works_when_nodes_are_fewer_than_configured" {
  command = apply

  variables {
    replicas_per_node_group             = 2
    cloudwatch_alarm_engine_cpu_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.engine_cpu_utilization) == 3
    error_message = "num_cache_clusters is ignored after creation, so a higher replica count must not break the plan."
  }
}

run "covers_every_shard_in_cluster_mode" {
  command = plan

  variables {
    cluster_mode_enabled                = true
    num_node_groups                     = 3
    cloudwatch_alarm_engine_cpu_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.engine_cpu_utilization) == 6
    error_message = "Cluster mode needs one alarm per node: 3 shards with 2 nodes each."
  }
}

run "skipped_for_memcached" {
  command = plan

  variables {
    engine                              = "memcached"
    engine_major_version                = "1.6"
    engine_minor_version                = "22"
    cloudwatch_alarm_engine_cpu_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.engine_cpu_utilization) == 0
    error_message = "Memcached does not publish EngineCPUUtilization."
  }
}

run "skipped_for_serverless" {
  command = plan

  variables {
    serverless_enabled                  = true
    cloudwatch_alarm_engine_cpu_enabled = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.engine_cpu_utilization) == 0
    error_message = "Serverless caches do not publish EngineCPUUtilization."
  }
}

run "rejects_a_period_shorter_than_the_metric" {
  command = plan

  variables {
    cloudwatch_alarm_engine_cpu_period = 30
  }

  expect_failures = [var.cloudwatch_alarm_engine_cpu_period]
}

run "rejects_a_window_longer_than_cloudwatch_allows" {
  command = plan

  variables {
    cloudwatch_alarm_engine_cpu_period             = 900
    cloudwatch_alarm_engine_cpu_evaluation_periods = 97
  }

  expect_failures = [var.cloudwatch_alarm_engine_cpu_evaluation_periods]
}
