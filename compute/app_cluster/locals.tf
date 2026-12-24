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
    Module    = "compute/app_cluster"
  }
  tags = merge(local.default_tags, var.tags)

  router_name = "${var.name}-router"

  # ECS task role the router tasks assume to publish CloudWatch metrics and
  # prove their identity to Ravion via STS GetCallerIdentity. An EC2 router runs
  # as rvn-app-router-<name>, which it needs until the tasks have taken over.
  router_role_name           = "rvn-app-router-task-${var.name}"
  router_execution_role_name = "rvn-app-router-exec-${var.name}"

  # Tag marking the cluster's router resources.
  router_tag_key = "ravion:app-router"

  # Ports the router listens on. The load balancer terminates TLS and hands
  # the router plain TCP wrapped in HAProxy PROXY protocol v2.
  router_ports = {
    traffic  = 8080 # app requests, from the TLS listener (PROXY v2)
    redirect = 8081 # plain HTTP, answered with a redirect to HTTPS (PROXY v2)
    health   = 8082 # /healthz, for the load balancer's health checks (plain HTTP)
  }
  router_port_purposes = {
    traffic  = "app traffic"
    redirect = "HTTP redirects"
    health   = "health checks"
  }

  # Host ports a sandbox host serves an app's ports on, its own health port
  # (the last one) included. The router reaches the hosts on these and nothing
  # else.
  app_port_range = {
    from = 20000
    to   = 20999
  }

  # Every IPv4 range of the VPC, the primary one and those associated after
  # it: the execution environment's hosts may run in a subnet of any of them.
  # A range being removed from the VPC is left out.
  vpc_cidr_blocks = toset(concat(
    [data.aws_vpc.this.cidr_block],
    [for association in data.aws_vpc.this.cidr_block_associations : association.cidr_block if association.state == "associated"],
  ))

  # Target group names share ELBv2's 32-character limit with the load balancer.
  # IP target groups use a distinct -https-ip / -http-ip suffix so upgrading an
  # existing instance-backed cluster with create_before_destroy never collides
  # with the legacy -https / -http target group names.
  target_group_name_prefix = length(var.name) <= 23 ? var.name : "${substr(var.name, 0, 14)}-${substr(sha1(var.name), 0, 8)}"

  # AWS APIs are always HTTPS on 443. A control plane on another port needs
  # that port as well.
  router_api_url     = coalesce(var.ravion_api_url, "https://api.ravion.com")
  ravion_api_port    = try(tonumber(regex(":([0-9]+)$", var.ravion_api_url)[0]), 443)
  router_https_ports = toset([for port in [443, local.ravion_api_port] : tostring(port)])

  # Private ECR images need pull permissions on the ECS execution role.
  router_is_private_ecr = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.", var.router_image))

  # Keep at least one task on on-demand Fargate when Fargate Spot is enabled so
  # a spot interruption never takes the cluster's router offline.
  router_capacity_provider_strategy = var.router_use_spot ? [
    {
      capacity_provider = "FARGATE"
      base              = 1
      weight            = 1
    },
    {
      capacity_provider = "FARGATE_SPOT"
      base              = 0
      weight            = 2
    },
    ] : [
    {
      capacity_provider = "FARGATE"
      base              = 0
      weight            = 1
    },
  ]
}
