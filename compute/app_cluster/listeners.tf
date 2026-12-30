################################################################################
# Listeners
################################################################################

# ECS refuses a service whose target groups are on no load balancer, and the two
# listeners below must send traffic to the tasks only once they are healthy.
# These listeners put the target groups on the load balancer first. Its security
# group lets nobody reach their ports.
resource "aws_lb_listener" "router_attachment" {
  for_each = {
    traffic  = { port = local.router_ports.traffic, target_group_arn = aws_lb_target_group.traffic.arn }
    redirect = { port = local.router_ports.redirect, target_group_arn = aws_lb_target_group.redirect.arn }
  }

  load_balancer_arn = aws_lb.this.arn
  port              = each.value.port
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = each.value.target_group_arn
  }

  tags = merge(local.tags, {
    Name = "${var.name}-${each.key}-attachment"
  })
}

# TLS ends here. No ALPN policy: one that offers HTTP/2 would hand the router
# HTTP/2 frames over plain TCP, and the router is sent HTTP/1.1.
resource "aws_lb_listener" "tls" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "TLS"
  ssl_policy        = var.ssl_policy
  certificate_arn   = ravion_aws_acm_certificate.this.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.traffic.arn
  }

  tags = merge(local.tags, {
    Name = "${var.name}-tls"
  })

  depends_on = [aws_ecs_service.router]
}

# A load balancer that does not speak HTTP cannot redirect, so plain HTTP goes
# to the router, which answers it with a redirect to HTTPS.
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.redirect.arn
  }

  tags = merge(local.tags, {
    Name = "${var.name}-http"
  })

  depends_on = [aws_ecs_service.router]
}
