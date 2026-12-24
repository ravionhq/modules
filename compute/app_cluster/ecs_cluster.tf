################################################################################
# ECS Cluster for the Router
################################################################################

resource "aws_ecs_cluster" "router" {
  name = local.router_name

  setting {
    name  = "containerInsights"
    value = "disabled"
  }

  tags = merge(local.tags, {
    Name                   = local.router_name
    (local.router_tag_key) = var.module_instance_id
  })
}

resource "aws_ecs_cluster_capacity_providers" "router" {
  cluster_name = aws_ecs_cluster.router.name

  capacity_providers = ["FARGATE", "FARGATE_SPOT"]

  dynamic "default_capacity_provider_strategy" {
    for_each = local.router_capacity_provider_strategy
    content {
      capacity_provider = default_capacity_provider_strategy.value.capacity_provider
      base              = default_capacity_provider_strategy.value.base
      weight            = default_capacity_provider_strategy.value.weight
    }
  }
}
