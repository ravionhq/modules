################################################################################
# ECS Task Definition and Service for the Router
################################################################################

resource "aws_ecs_task_definition" "router" {
  family                   = local.router_name
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = tostring(var.router_cpu)
  memory                   = tostring(var.router_memory)
  execution_role_arn       = aws_iam_role.router_execution.arn
  task_role_arn            = aws_iam_role.router.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.router_architecture
  }

  container_definitions = jsonencode([
    {
      name                   = "app-router"
      image                  = var.router_image
      essential              = true
      readonlyRootFilesystem = !var.ecs_exec_enabled
      # The longest Fargate allows. The router drains for 100 s once told to stop,
      # and then gives its last requests 10 s.
      stopTimeout = 120
      command = [
        "--listen", ":${local.router_ports.traffic}",
        "--listen-redirect", ":${local.router_ports.redirect}",
        "--listen-health", ":${local.router_ports.health}",
        "--proxy-protocol",
        "--drain-delay", "100s",
      ]
      environment = [
        {
          name  = "RAVION_API_URL"
          value = local.router_api_url
        },
        {
          name  = "RAVION_ROUTER_ID"
          value = var.module_instance_id
        },
      ]
      portMappings = [
        {
          name          = "traffic"
          containerPort = local.router_ports.traffic
          hostPort      = local.router_ports.traffic
          protocol      = "tcp"
        },
        {
          name          = "redirect"
          containerPort = local.router_ports.redirect
          hostPort      = local.router_ports.redirect
          protocol      = "tcp"
        },
        {
          name          = "health"
          containerPort = local.router_ports.health
          hostPort      = local.router_ports.health
          protocol      = "tcp"
        },
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.router.name
          "awslogs-region"        = local.region
          "awslogs-stream-prefix" = "router"
        }
      }
    }
  ])

  tags = merge(local.tags, {
    Name                   = local.router_name
    (local.router_tag_key) = var.module_instance_id
  })
}

resource "aws_ecs_service" "router" {
  name                               = local.router_name
  cluster                            = aws_ecs_cluster.router.id
  task_definition                    = aws_ecs_task_definition.router.arn
  desired_count                      = var.router_min_tasks
  enable_execute_command             = var.ecs_exec_enabled
  health_check_grace_period_seconds  = 60
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  propagate_tags                     = "SERVICE"
  # The listeners send traffic to the service once this returns.
  wait_for_steady_state = true

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  dynamic "capacity_provider_strategy" {
    for_each = local.router_capacity_provider_strategy
    content {
      capacity_provider = capacity_provider_strategy.value.capacity_provider
      base              = capacity_provider_strategy.value.base
      weight            = capacity_provider_strategy.value.weight
    }
  }

  network_configuration {
    subnets          = var.router_subnet_ids
    security_groups  = concat([aws_security_group.router.id], aws_security_group.router_tasks[*].id)
    assign_public_ip = var.router_public_ip_enabled
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.traffic.arn
    container_name   = "app-router"
    container_port   = local.router_ports.traffic
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.redirect.arn
    container_name   = "app-router"
    container_port   = local.router_ports.redirect
  }

  tags = merge(local.tags, {
    Name                   = local.router_name
    (local.router_tag_key) = var.module_instance_id
  })

  lifecycle {
    ignore_changes = [desired_count]
  }

  depends_on = [
    aws_ecs_cluster_capacity_providers.router,
    aws_lb_listener.router_attachment,
    aws_vpc_security_group_ingress_rule.sandbox_hosts_from_router,
  ]
}
