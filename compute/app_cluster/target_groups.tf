################################################################################
# Target Groups
################################################################################

# IP targets are required for ECS Fargate (awsvpc). Disabling client IP
# preservation lets the router security group allow only the load balancer's
# security group, while PROXY protocol v2 still passes the real client address
# to the router for X-Forwarded-For. Both groups health check HTTP /healthz on
# port 8082 (without PROXY protocol).

resource "aws_lb_target_group" "traffic" {
  name        = "${local.target_group_name_prefix}-https-ip"
  port        = local.router_ports.traffic
  protocol    = "TCP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  preserve_client_ip   = false
  proxy_protocol_v2    = true
  deregistration_delay = 30

  health_check {
    protocol            = "HTTP"
    port                = local.router_ports.health
    path                = "/healthz"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = merge(local.tags, {
    Name                   = "${var.name}-https"
    (local.router_tag_key) = var.module_instance_id
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_lb_target_group" "redirect" {
  name        = "${local.target_group_name_prefix}-http-ip"
  port        = local.router_ports.redirect
  protocol    = "TCP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  preserve_client_ip   = false
  proxy_protocol_v2    = true
  deregistration_delay = 30

  health_check {
    protocol            = "HTTP"
    port                = local.router_ports.health
    path                = "/healthz"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = merge(local.tags, {
    Name                   = "${var.name}-http"
    (local.router_tag_key) = var.module_instance_id
  })

  lifecycle {
    create_before_destroy = true
  }
}
