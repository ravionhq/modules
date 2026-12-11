################################################################################
# Application Auto Scaling for the Router Service
################################################################################

resource "aws_appautoscaling_target" "router" {
  min_capacity       = var.router_min_tasks
  max_capacity       = var.router_max_tasks
  resource_id        = "service/${aws_ecs_cluster.router.name}/${aws_ecs_service.router.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"

  tags = merge(local.tags, {
    (local.router_tag_key) = var.module_instance_id
  })

  lifecycle {
    ignore_changes = [suspended_state]
  }
}

resource "aws_appautoscaling_policy" "router_cpu" {
  name               = "${local.router_name}-cpu"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.router.resource_id
  scalable_dimension = aws_appautoscaling_target.router.scalable_dimension
  service_namespace  = aws_appautoscaling_target.router.service_namespace

  target_tracking_scaling_policy_configuration {
    target_value       = 70
    scale_in_cooldown  = 300
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

resource "aws_appautoscaling_policy" "router_memory" {
  name               = "${local.router_name}-memory"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.router.resource_id
  scalable_dimension = aws_appautoscaling_target.router.scalable_dimension
  service_namespace  = aws_appautoscaling_target.router.service_namespace

  target_tracking_scaling_policy_configuration {
    target_value       = 75
    scale_in_cooldown  = 300
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageMemoryUtilization"
    }
  }
}
