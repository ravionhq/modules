# App Cluster module tests. Run from the module root: tofu test
#
# Every run is a plan against mocked providers: nothing is created.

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
      region = "us-east-2"
    }
  }

  override_data {
    target = data.aws_partition.current
    values = {
      partition = "aws"
    }
  }

  # A VPC with a secondary range, and a range being removed from it.
  override_data {
    target = data.aws_vpc.this
    values = {
      cidr_block = "10.0.0.0/16"
      cidr_block_associations = [
        { association_id = "vpc-cidr-assoc-0a", cidr_block = "10.0.0.0/16", state = "associated" },
        { association_id = "vpc-cidr-assoc-0b", cidr_block = "10.1.0.0/16", state = "associated" },
        { association_id = "vpc-cidr-assoc-0c", cidr_block = "10.2.0.0/16", state = "disassociating" },
      ]
    }
  }

  override_resource {
    target = aws_lb.this
    values = {
      arn        = "arn:aws:elasticloadbalancing:us-east-2:123456789012:loadbalancer/net/apps/1234567890123456"
      arn_suffix = "net/apps/1234567890123456"
      dns_name   = "apps-1234567890123456.elb.us-east-2.amazonaws.com"
      zone_id    = "ZLMOA37VPKANP"
    }
  }

  override_resource {
    target = aws_lb_target_group.traffic
    values = {
      arn        = "arn:aws:elasticloadbalancing:us-east-2:123456789012:targetgroup/apps-https/1111111111111111"
      arn_suffix = "targetgroup/apps-https/1111111111111111"
    }
  }

  override_resource {
    target = aws_lb_target_group.redirect
    values = {
      arn = "arn:aws:elasticloadbalancing:us-east-2:123456789012:targetgroup/apps-http/2222222222222222"
    }
  }

  override_resource {
    target = aws_security_group.load_balancer
    values = {
      id = "sg-0aaaaaaaaaaaaaaaa"
    }
  }

  override_resource {
    target = aws_security_group.router
    values = {
      id = "sg-0bbbbbbbbbbbbbbbb"
    }
  }

  override_resource {
    target = aws_security_group.router_tasks
    values = {
      id = "sg-0dddddddddddddddd"
    }
  }

  override_resource {
    target = aws_lb_listener.tls
    values = {
      arn = "arn:aws:elasticloadbalancing:us-east-2:123456789012:listener/net/apps/1234567890123456/3333333333333333"
    }
  }

  override_resource {
    target = aws_iam_role.router
    values = {
      arn = "arn:aws:iam::123456789012:role/rvn-app-router-task-apps"
    }
  }

  override_resource {
    target = aws_iam_role.router_execution
    values = {
      arn = "arn:aws:iam::123456789012:role/rvn-app-router-exec-apps"
    }
  }

  override_resource {
    target = aws_cloudwatch_log_group.router
    values = {
      arn = "arn:aws:logs:us-east-2:123456789012:log-group:/ecs/apps-router"
    }
  }

  override_resource {
    target = aws_ecs_cluster.router
    values = {
      id  = "arn:aws:ecs:us-east-2:123456789012:cluster/apps-router"
      arn = "arn:aws:ecs:us-east-2:123456789012:cluster/apps-router"
    }
  }

  override_resource {
    target = aws_ecs_task_definition.router
    values = {
      arn = "arn:aws:ecs:us-east-2:123456789012:task-definition/apps-router:1"
    }
  }
}

mock_provider "ravion" {
  override_resource {
    target = ravion_aws_acm_certificate.this
    values = {
      id          = "cert_test"
      arn         = "arn:aws:acm:us-east-2:123456789012:certificate/99999999-9999-9999-9999-999999999999"
      domain_name = "apps.example-apex.test"
      status      = "ISSUED"
    }
  }
}

variables {
  name                     = "apps"
  module_instance_id       = "minst_test"
  execution_environment_id = "ee_test"
  ravion_aws_account_id    = "aws_testaccount"
  ravion_domain_name       = "apps"
  ravion_api_url           = "https://api.example.test"
  region                   = "us-east-2"
  vpc_id                   = "vpc-12345678"
  public_subnet_ids        = ["subnet-0a", "subnet-0b"]
  router_subnet_ids        = ["subnet-1a", "subnet-1b"]
}

run "load_balancer_terminates_tls_with_the_wildcard_certificate" {
  command = plan

  assert {
    condition     = aws_lb.this.load_balancer_type == "network" && aws_lb.this.internal == false && aws_lb.this.enable_cross_zone_load_balancing == true
    error_message = "The entry point must be an internet-facing Network Load Balancer with cross-zone load balancing"
  }

  assert {
    condition     = aws_lb.this.subnets == toset(["subnet-0a", "subnet-0b"]) && aws_lb.this.security_groups == toset(["sg-0aaaaaaaaaaaaaaaa"])
    error_message = "The load balancer must sit in the public subnets behind its own security group"
  }

  assert {
    condition     = aws_lb_listener.tls.port == 443 && aws_lb_listener.tls.protocol == "TLS" && aws_lb_listener.tls.certificate_arn == ravion_aws_acm_certificate.this.arn
    error_message = "The TLS listener on 443 must serve the wildcard certificate as its default certificate"
  }

  assert {
    condition     = aws_lb_listener.tls.ssl_policy == "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09" && aws_lb_listener.tls.alpn_policy == null
    error_message = "The TLS listener must use a TLS 1.2+ policy and must not negotiate HTTP/2, which the router is not handed over plain TCP"
  }

  assert {
    condition     = aws_lb_listener.tls.default_action[0].type == "forward" && aws_lb_listener.tls.default_action[0].target_group_arn == aws_lb_target_group.traffic.arn
    error_message = "The TLS listener must forward to the router's traffic port"
  }

  assert {
    condition     = aws_lb_listener.http.port == 80 && aws_lb_listener.http.protocol == "TCP" && aws_lb_listener.http.default_action[0].target_group_arn == aws_lb_target_group.redirect.arn
    error_message = "The TCP listener on 80 must forward to the router's redirect port"
  }
}

run "target_groups_reach_the_router_ports" {
  command = plan

  assert {
    condition     = aws_lb_target_group.traffic.port == 8080 && aws_lb_target_group.traffic.protocol == "TCP" && aws_lb_target_group.traffic.target_type == "ip"
    error_message = "Decrypted traffic must reach the Fargate router tasks on TCP 8080 with IP targets"
  }

  assert {
    condition     = aws_lb_target_group.redirect.port == 8081 && aws_lb_target_group.redirect.protocol == "TCP" && aws_lb_target_group.redirect.target_type == "ip"
    error_message = "Plain HTTP must reach the Fargate router tasks on TCP 8081 with IP targets"
  }

  assert {
    condition = alltrue([
      for target_group in [aws_lb_target_group.traffic, aws_lb_target_group.redirect] :
      target_group.health_check[0].protocol == "HTTP" && target_group.health_check[0].port == "8082" && target_group.health_check[0].path == "/healthz" && target_group.health_check[0].matcher == "200"
    ])
    error_message = "Both target groups must health check the router over HTTP on /healthz, port 8082"
  }

  assert {
    condition     = aws_lb_target_group.traffic.preserve_client_ip == "false" && aws_lb_target_group.redirect.preserve_client_ip == "false"
    error_message = "Client IP preservation must be disabled so NLB SG referencing stays intact on IP targets"
  }

  assert {
    condition     = aws_lb_target_group.traffic.proxy_protocol_v2 == true && aws_lb_target_group.redirect.proxy_protocol_v2 == true
    error_message = "Both target groups must enable PROXY protocol v2 so the router sees the real client IP"
  }

  assert {
    condition = alltrue([
      for target_group in [aws_lb_target_group.traffic, aws_lb_target_group.redirect] :
      target_group.tags["ravion:app-router"] == "minst_test"
    ])
    error_message = "Both target groups must be tagged ravion:app-router with the cluster's id"
  }

  assert {
    condition     = aws_lb_target_group.traffic.deregistration_delay == "30" && aws_lb_target_group.redirect.deregistration_delay == "30"
    error_message = "Target groups must use a 30 second deregistration delay to match router draining"
  }

  assert {
    condition     = aws_lb_target_group.traffic.name == "apps-https-ip" && aws_lb_target_group.redirect.name == "apps-http-ip"
    error_message = "Short names must be kept readable in the IP target group names"
  }
}

run "long_names_fit_the_target_group_name_limit" {
  command = plan

  variables {
    name = "a-thirty-two-character-name-0001"
  }

  assert {
    condition     = length(aws_lb_target_group.traffic.name) <= 32 && length(aws_lb_target_group.redirect.name) <= 32
    error_message = "Target group names must fit in 32 characters"
  }

  assert {
    condition     = aws_lb_target_group.traffic.name != aws_lb_target_group.redirect.name && endswith(aws_lb_target_group.traffic.name, "-https-ip") && endswith(aws_lb_target_group.redirect.name, "-http-ip")
    error_message = "A shortened name must still tell the two IP target groups apart"
  }
}

run "wildcard_certificate_points_at_the_load_balancer" {
  command = plan

  assert {
    condition     = ravion_aws_acm_certificate.this.wildcard == true && ravion_aws_acm_certificate.this.name == "apps"
    error_message = "The module must issue one wildcard certificate under the domain name leaf"
  }

  assert {
    condition     = ravion_aws_acm_certificate.this.module_instance_id == "minst_test" && ravion_aws_acm_certificate.this.aws_account_id == "aws_testaccount" && ravion_aws_acm_certificate.this.aws_region == "us-east-2"
    error_message = "The certificate must carry the module instance, account and region"
  }

  assert {
    condition     = ravion_aws_acm_certificate.this.target_dns_name == aws_lb.this.dns_name && ravion_aws_acm_certificate.this.target_zone_id == aws_lb.this.zone_id
    error_message = "The wildcard record must point at the load balancer"
  }
}

run "wildcard_domain_defaults_to_the_module_given_id" {
  command = plan

  variables {
    ravion_domain_name       = null
    module_instance_given_id = "cluster"
  }

  assert {
    condition     = ravion_aws_acm_certificate.this.name == "cluster"
    error_message = "With no ravion_domain_name the wildcard's name leaf must be the module instance given id"
  }
}

run "no_custom_domains_adds_nothing_to_the_listener" {
  command = plan

  assert {
    condition     = length(ravion_aws_acm_certificate.custom) == 0 && length(ravion_domain.custom) == 0
    error_message = "With no custom domains the module must issue no second certificate and allocate no domain"
  }

  assert {
    condition     = length(output.custom_domain_names) == 0 && output.custom_certificate_arn == null
    error_message = "With no custom domains the custom domain outputs must be empty"
  }
}

run "custom_domains_share_one_certificate_on_the_tls_listener" {
  command = plan

  variables {
    domains = ["*.apps.example.com", "*.dev.example.org"]
  }

  assert {
    condition     = length(ravion_aws_acm_certificate.custom) == 1 && ravion_aws_acm_certificate.custom[0].domains == toset(["*.apps.example.com", "*.dev.example.org"])
    error_message = "Every custom domain must be a name on one certificate"
  }

  assert {
    condition     = ravion_aws_acm_certificate.custom[0].target_arn == aws_lb_listener.tls.arn
    error_message = "The custom domains' certificate must be attached to the TLS listener"
  }

  assert {
    condition     = aws_lb_listener.tls.certificate_arn == ravion_aws_acm_certificate.this.arn
    error_message = "The managed wildcard certificate must stay the TLS listener's default certificate"
  }

  assert {
    condition     = output.custom_domain_names == tolist(["*.apps.example.com", "*.dev.example.org"])
    error_message = "custom_domain_names must list the custom domains as given"
  }

  assert {
    condition     = tolist(output.custom_domain_apexes) == tolist(["apps.example.com", "dev.example.org"])
    error_message = "custom_domain_apexes must list each custom domain without its *., in the order given: apps are served one label below each"
  }
}

run "each_custom_domain_points_at_the_load_balancer" {
  command = plan

  variables {
    domains = ["*.apps.example.com", "*.dev.example.org"]
  }

  assert {
    condition     = toset(keys(ravion_domain.custom)) == toset(["*.apps.example.com", "*.dev.example.org"])
    error_message = "Each custom domain must get exactly one domain allocation"
  }

  assert {
    condition = alltrue([
      for domain, allocation in ravion_domain.custom :
      allocation.name == domain && allocation.module_instance_id == "minst_test" && allocation.target_dns_name == aws_lb.this.dns_name && allocation.target_zone_id == aws_lb.this.zone_id
    ])
    error_message = "Each custom domain must be allocated to this module instance and routed to the load balancer"
  }
}

run "custom_domains_are_normalized" {
  command = plan

  variables {
    domains = [" *.Apps.Example.com. ", "*.apps.example.com", ""]
  }

  assert {
    condition     = ravion_aws_acm_certificate.custom[0].domains == toset(["*.apps.example.com"]) && toset(keys(ravion_domain.custom)) == toset(["*.apps.example.com"])
    error_message = "Custom domains must be lowercased, trimmed of whitespace and a trailing dot, and listed once; blank entries must be dropped"
  }

  assert {
    condition     = tolist(output.custom_domain_apexes) == tolist(["apps.example.com"])
    error_message = "custom_domain_apexes must hold the normalized custom domains"
  }
}

run "custom_domain_under_the_ravion_apex_is_refused" {
  command = plan

  variables {
    domains = ["*.team.example-apex.test"]
  }

  expect_failures = [ravion_aws_acm_certificate.custom]
}

run "load_balancer_security_group_admits_the_listeners_only" {
  command = plan

  variables {
    ingress_cidr_blocks = ["203.0.113.0/24", "198.51.100.0/24"]
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.load_balancer) == 4
    error_message = "Each allowed CIDR must get exactly one rule per listener"
  }

  assert {
    condition = alltrue([
      for rule in aws_vpc_security_group_ingress_rule.load_balancer :
      rule.security_group_id == "sg-0aaaaaaaaaaaaaaaa" && rule.ip_protocol == "tcp" && rule.from_port == rule.to_port && contains([80, 443], rule.from_port) && contains(["203.0.113.0/24", "198.51.100.0/24"], rule.cidr_ipv4)
    ])
    error_message = "The load balancer must accept only TCP 443 and 80 from the allowed CIDRs"
  }

  assert {
    condition = length(aws_vpc_security_group_egress_rule.load_balancer) == 3 && alltrue([
      for rule in aws_vpc_security_group_egress_rule.load_balancer :
      rule.security_group_id == "sg-0aaaaaaaaaaaaaaaa" && rule.referenced_security_group_id == "sg-0bbbbbbbbbbbbbbbb" && rule.cidr_ipv4 == null && rule.ip_protocol == "tcp" && rule.from_port == rule.to_port && contains([8080, 8081, 8082], rule.from_port)
    ])
    error_message = "The load balancer must reach only the router's three ports"
  }
}

run "empty_ingress_list_closes_the_load_balancer" {
  command = plan

  variables {
    ingress_cidr_blocks = []
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.load_balancer) == 0
    error_message = "An empty CIDR list must create no ingress rules"
  }
}

run "router_accepts_traffic_from_the_load_balancer_only" {
  command = plan

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.router) == 3
    error_message = "The router must have exactly one ingress rule per port it listens on"
  }

  assert {
    condition = alltrue([
      for rule in aws_vpc_security_group_ingress_rule.router :
      rule.security_group_id == "sg-0bbbbbbbbbbbbbbbb" && rule.referenced_security_group_id == "sg-0aaaaaaaaaaaaaaaa" && rule.cidr_ipv4 == null && rule.cidr_ipv6 == null && rule.prefix_list_id == null
    ])
    error_message = "Every router ingress rule must name the load balancer's security group as its only source"
  }

  assert {
    condition     = toset([for rule in aws_vpc_security_group_ingress_rule.router : rule.from_port]) == toset([8080, 8081, 8082]) && alltrue([for rule in aws_vpc_security_group_ingress_rule.router : rule.from_port == rule.to_port && rule.ip_protocol == "tcp"])
    error_message = "The router must accept TCP 8080, 8081 and 8082 and nothing else"
  }
}

run "router_reaches_the_control_plane_and_the_app_port_range_only" {
  command = plan

  assert {
    condition     = length(aws_vpc_security_group_egress_rule.router_https) == 1 && aws_vpc_security_group_egress_rule.router_https["443"].from_port == 443 && aws_vpc_security_group_egress_rule.router_https["443"].to_port == 443 && aws_vpc_security_group_egress_rule.router_https["443"].ip_protocol == "tcp" && aws_vpc_security_group_egress_rule.router_https["443"].cidr_ipv4 == "0.0.0.0/0"
    error_message = "The router's only route out of the VPC must be HTTPS"
  }

  assert {
    condition     = toset(keys(aws_vpc_security_group_egress_rule.router_to_sandbox_hosts)) == toset(["10.0.0.0/16", "10.1.0.0/16"])
    error_message = "The router must reach the app port range in every address range associated with the VPC, where the execution environment's hosts run, and in no range being removed"
  }

  assert {
    condition = alltrue([
      for cidr, rule in aws_vpc_security_group_egress_rule.router_to_sandbox_hosts :
      rule.security_group_id == "sg-0bbbbbbbbbbbbbbbb" && rule.cidr_ipv4 == cidr && rule.referenced_security_group_id == null && rule.ip_protocol == "tcp" && rule.from_port == 20000 && rule.to_port == 20999
    ])
    error_message = "Inside the VPC the router must reach TCP 20000-20999, the ports sandbox hosts serve apps and their health check on, and nothing else"
  }
}

run "router_reaches_a_vpc_with_one_range" {
  command = plan

  override_data {
    target = data.aws_vpc.this
    values = {
      cidr_block              = "172.31.0.0/16"
      cidr_block_associations = []
    }
  }

  assert {
    condition     = toset(keys(aws_vpc_security_group_egress_rule.router_to_sandbox_hosts)) == toset(["172.31.0.0/16"])
    error_message = "The router must reach the VPC's primary range"
  }
}

run "router_reaches_the_vpc_it_runs_in" {
  command = plan

  assert {
    condition     = data.aws_vpc.this.id == "vpc-12345678"
    error_message = "The router's ranges must be the cluster's VPC's"
  }
}

run "control_plane_on_another_port_gets_its_own_egress_rule" {
  command = plan

  variables {
    ravion_api_url = "https://control.example.test:8443"
  }

  assert {
    condition     = toset(keys(aws_vpc_security_group_egress_rule.router_https)) == toset(["443", "8443"])
    error_message = "A control plane on another port must be reachable, beside 443 for AWS APIs"
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.router_https["8443"].from_port == 8443 && aws_vpc_security_group_egress_rule.router_https["8443"].to_port == 8443
    error_message = "The extra rule must open the control plane's port only"
  }
}

run "no_control_plane_url_opens_https_only" {
  command = plan

  variables {
    ravion_api_url = null
  }

  assert {
    condition     = toset(keys(aws_vpc_security_group_egress_rule.router_https)) == toset(["443"])
    error_message = "Without a control plane URL the router must reach port 443 alone"
  }
}

run "router_may_publish_metrics_in_its_namespace_only" {
  command = plan

  assert {
    condition     = aws_iam_role.router.name == "rvn-app-router-task-apps" && aws_iam_role.router.path == "/"
    error_message = "The router task role must be named rvn-app-router-task-<name> with no path, apart from the role an EC2 router runs as"
  }

  assert {
    condition     = jsondecode(aws_iam_role.router.assume_role_policy).Statement[0].Principal.Service == "ecs-tasks.amazonaws.com"
    error_message = "Only ECS tasks may assume the router's task role"
  }

  assert {
    condition     = aws_iam_role_policy.router_metrics.role == aws_iam_role.router.id && length(jsondecode(aws_iam_role_policy.router_metrics.policy).Statement) == 1
    error_message = "The router's role must hold one inline statement"
  }

  assert {
    condition     = one(jsondecode(aws_iam_role_policy.router_metrics.policy).Statement).Effect == "Allow" && one(jsondecode(aws_iam_role_policy.router_metrics.policy).Statement).Action == "cloudwatch:PutMetricData" && one(jsondecode(aws_iam_role_policy.router_metrics.policy).Statement).Resource == "*"
    error_message = "The statement must allow cloudwatch:PutMetricData, which has no resource-level permissions, and nothing else"
  }

  assert {
    condition     = one(jsondecode(aws_iam_role_policy.router_metrics.policy).Statement).Condition == { StringEquals = { "cloudwatch:namespace" = "Ravion/AppRouter" } }
    error_message = "The router must publish metrics only in the Ravion/AppRouter namespace"
  }

  assert {
    condition     = length(aws_iam_role_policy.router_ecs_exec) == 0
    error_message = "ECS Exec must be disabled by default"
  }
}

run "ecs_fargate_service_runs_multi_az_with_autoscaling" {
  command = plan

  assert {
    condition     = aws_ecs_task_definition.router.network_mode == "awsvpc" && aws_ecs_task_definition.router.cpu == "256" && aws_ecs_task_definition.router.memory == "512"
    error_message = "Router task definition must default to Fargate awsvpc 256 CPU / 512 MiB"
  }

  assert {
    condition     = aws_ecs_task_definition.router.runtime_platform[0].cpu_architecture == "ARM64" && jsondecode(aws_ecs_task_definition.router.container_definitions)[0].readonlyRootFilesystem == true
    error_message = "Router tasks must default to ARM64 (Graviton) with a read-only root filesystem"
  }

  assert {
    condition     = aws_ecs_service.router.desired_count == 1 && aws_ecs_service.router.deployment_minimum_healthy_percent == 100 && aws_ecs_service.router.deployment_maximum_percent == 200
    error_message = "Router service must default to one task and allow a replacement to start before the old task stops"
  }

  assert {
    condition     = aws_ecs_service.router.deployment_circuit_breaker[0].enable == true && aws_ecs_service.router.deployment_circuit_breaker[0].rollback == true
    error_message = "Router service must enable the deployment circuit breaker with automatic rollback"
  }

  assert {
    condition     = length(aws_ecs_service.router.load_balancer) == 2
    error_message = "Router service must register with both HTTPS traffic and HTTP redirect target groups"
  }

  assert {
    condition     = aws_appautoscaling_target.router.min_capacity == 1 && aws_appautoscaling_target.router.max_capacity == 1
    error_message = "Application Auto Scaling must default to a fixed count of one router task"
  }

  assert {
    condition     = aws_appautoscaling_target.router.tags["ravion:app-router"] == var.module_instance_id && aws_ecs_service.router.tags["ravion:app-router"] == var.module_instance_id
    error_message = "The router service and scaling target must identify their App Cluster for start and stop."
  }
}

run "a_stopping_task_drains_within_its_stop_timeout" {
  command = plan

  assert {
    condition     = jsondecode(aws_ecs_task_definition.router.container_definitions)[0].stopTimeout == 120 && contains(jsondecode(aws_ecs_task_definition.router.container_definitions)[0].command, "100s")
    error_message = "A stopping task must drain for 100 seconds and be killed no sooner than 120"
  }
}

run "traffic_moves_to_the_tasks_once_they_are_healthy" {
  command = plan

  assert {
    condition     = aws_ecs_service.router.wait_for_steady_state == true
    error_message = "The listeners must wait until the service is steady"
  }

  assert {
    condition     = { for name, listener in aws_lb_listener.router_attachment : name => listener.port } == { traffic = 8080, redirect = 8081 }
    error_message = "Both target groups must be on the load balancer before the service exists"
  }

  assert {
    condition     = alltrue([for rule in aws_vpc_security_group_ingress_rule.load_balancer : contains([443, 80], rule.from_port)])
    error_message = "Nobody may reach the attachment listeners"
  }
}

run "container_insights_are_off" {
  command = plan

  assert {
    condition     = one(aws_ecs_cluster.router.setting).value == "disabled"
    error_message = "Container Insights bills custom metrics the module does not read"
  }
}

run "tasks_have_no_public_ip_by_default" {
  command = plan

  assert {
    condition     = aws_ecs_service.router.network_configuration[0].assign_public_ip == false
    error_message = "Router tasks must have no public IP address unless asked for"
  }
}

run "tasks_in_public_subnets_can_have_a_public_ip" {
  command = plan

  variables {
    router_public_ip_enabled = true
  }

  assert {
    condition     = aws_ecs_service.router.network_configuration[0].assign_public_ip == true
    error_message = "router_public_ip_enabled must give the router tasks a public IP address"
  }
}

run "router_uses_custom_scaling_limits" {
  command = plan

  variables {
    router_min_tasks = 2
    router_max_tasks = 5
  }

  assert {
    condition     = aws_ecs_service.router.desired_count == 2 && aws_appautoscaling_target.router.min_capacity == 2 && aws_appautoscaling_target.router.max_capacity == 5
    error_message = "The router must start at the configured minimum and scale within the selected range"
  }
}

run "sandbox_host_security_group_gets_ingress_rule_when_provided" {
  command = plan

  variables {
    sandbox_host_security_group_id = "sg-0cccccccccccccccc"
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.sandbox_hosts_from_router) == 1 && aws_vpc_security_group_ingress_rule.sandbox_hosts_from_router[0].security_group_id == "sg-0cccccccccccccccc" && aws_vpc_security_group_ingress_rule.sandbox_hosts_from_router[0].referenced_security_group_id == "sg-0dddddddddddddddd" && aws_vpc_security_group_ingress_rule.sandbox_hosts_from_router[0].from_port == 20000 && aws_vpc_security_group_ingress_rule.sandbox_hosts_from_router[0].to_port == 20999
    error_message = "Providing sandbox_host_security_group_id must admit the router security group on TCP 20000-20999"
  }

  assert {
    condition     = aws_ecs_service.router.network_configuration[0].security_groups == toset(["sg-0bbbbbbbbbbbbbbbb", "sg-0dddddddddddddddd"])
    error_message = "Tasks need the router group and a separate host access group so the legacy EC2 rule can be removed independently"
  }
}

run "ecs_exec_adds_ssmmessages_policy_when_enabled" {
  command = plan

  variables {
    ecs_exec_enabled = true
  }

  assert {
    condition     = length(aws_iam_role_policy.router_ecs_exec) == 1 && aws_ecs_service.router.enable_execute_command == true && jsondecode(aws_ecs_task_definition.router.container_definitions)[0].readonlyRootFilesystem == false
    error_message = "Enabling ecs_exec_enabled must attach the ECS Exec inline policy, enable execute command, and make the root filesystem writable"
  }
}

run "outputs_feed_the_apps_block" {
  command = plan

  assert {
    condition     = output.wildcard_domain_name == "apps.example-apex.test"
    error_message = "wildcard_domain_name must be the certificate's apex, without *."
  }

  assert {
    condition     = output.router_subnet_ids == tolist(["subnet-1a", "subnet-1b"])
    error_message = "router_subnet_ids must be the subnets the router runs in"
  }

  assert {
    condition     = output.router_security_group_id == "sg-0bbbbbbbbbbbbbbbb"
    error_message = "router_security_group_id must be the router's security group, not the load balancer's"
  }

  assert {
    condition     = output.router_role_arn == "arn:aws:iam::123456789012:role/rvn-app-router-task-apps"
    error_message = "router_role_arn must be the ARN of the router's ECS task role"
  }

  assert {
    condition     = output.router_ecs_cluster_arn == "arn:aws:ecs:us-east-2:123456789012:cluster/apps-router" && output.router_ecs_cluster_name == "apps-router" && output.router_ecs_service_name == "apps-router"
    error_message = "ECS outputs must name the router's ECS cluster and service"
  }

  assert {
    condition     = output.traffic_target_group_arn == "arn:aws:elasticloadbalancing:us-east-2:123456789012:targetgroup/apps-https/1111111111111111" && output.redirect_target_group_arn == "arn:aws:elasticloadbalancing:us-east-2:123456789012:targetgroup/apps-http/2222222222222222"
    error_message = "The target group outputs must be the traffic and redirect target groups"
  }

  assert {
    condition     = output.tls_listener_arn == "arn:aws:elasticloadbalancing:us-east-2:123456789012:listener/net/apps/1234567890123456/3333333333333333"
    error_message = "tls_listener_arn must be the TLS listener, where Ravion attaches the certificates of apps' own domains"
  }

  assert {
    condition     = length(output.custom_domain_apexes) == 0
    error_message = "With no custom domains the apps are served under no custom apex"
  }
}

run "outputs_describe_the_load_balancer_and_where_it_runs" {
  command = plan

  assert {
    condition     = output.load_balancer_dns_name == "apps-1234567890123456.elb.us-east-2.amazonaws.com" && output.load_balancer_zone_id == "ZLMOA37VPKANP" && output.load_balancer_arn == "arn:aws:elasticloadbalancing:us-east-2:123456789012:loadbalancer/net/apps/1234567890123456"
    error_message = "The load balancer outputs must describe the load balancer"
  }

  assert {
    condition     = output.load_balancer_arn_suffix == "net/apps/1234567890123456" && output.traffic_target_group_arn_suffix == "targetgroup/apps-https/1111111111111111"
    error_message = "The load balancer and traffic target group must be named the way their CloudWatch metrics are"
  }

  assert {
    condition     = output.aws_account_id == "123456789012" && output.region == "us-east-2"
    error_message = "The account and region outputs must describe where the resources live"
  }
}

run "no_listed_secrets_leaves_the_secrets_role_without_a_policy" {
  command = plan

  assert {
    condition     = aws_iam_role.app_secrets.name == "rvn-ci-app-secrets-minst_test" && length(aws_iam_role_policy.app_secrets_read) == 0
    error_message = "A cluster that lists no secrets must still have its secrets role, with no policy"
  }

  assert {
    condition     = output.app_secrets == []
    error_message = "A cluster that lists no secrets hands Ravion none"
  }
}

run "apps_read_only_the_listed_secrets_as_a_role_only_the_sandbox_hosts_assume" {
  command = plan

  variables {
    secrets = [
      { name = "DATABASE_URL", value_from = "arn:aws:secretsmanager:us-east-2:123456789012:secret:shop/api-AbCdEf:DATABASE_URL::" },
      { name = "DATABASE_PASSWORD", value_from = "arn:aws:secretsmanager:us-east-2:123456789012:secret:shop/api-AbCdEf:password::" },
      { name = "API_TOKEN", value_from = "arn:aws:ssm:us-east-2:123456789012:parameter/shop/token" },
    ]
    secret_kms_key_arns = ["arn:aws:kms:us-east-2:123456789012:key/1234abcd-12ab-34cd-56ef-1234567890ab"]
  }

  assert {
    condition     = aws_iam_role.app_secrets.name == "rvn-ci-app-secrets-minst_test" && aws_iam_role.app_secrets.path == "/rvn-ci/"
    error_message = "A sandbox host may assume only roles under /rvn-ci/ named rvn-ci-*"
  }

  assert {
    condition = jsondecode(aws_iam_role.app_secrets.assume_role_policy).Statement == [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::123456789012:root" }
      Condition = { ArnEquals = { "aws:PrincipalArn" = "arn:aws:iam::123456789012:role/rvn-sandbox-host-ee_test" } }
    }]
    error_message = "Only the role of the cluster's sandbox hosts, in this account, may assume the secrets role: no role of Ravion's"
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.app_secrets_read[0].policy).Statement == [
      { Sid = "ReadListedSecrets", Action = ["secretsmanager:GetSecretValue"], Effect = "Allow", Resource = ["arn:aws:secretsmanager:us-east-2:123456789012:secret:shop/api-AbCdEf"] },
      { Sid = "ReadListedParameters", Action = ["ssm:GetParameter"], Effect = "Allow", Resource = ["arn:aws:ssm:us-east-2:123456789012:parameter/shop/token"] },
      { Sid = "DecryptWithListedKeys", Action = ["kms:Decrypt"], Effect = "Allow", Resource = ["arn:aws:kms:us-east-2:123456789012:key/1234abcd-12ab-34cd-56ef-1234567890ab"] },
    ]
    error_message = "The secrets role must read the secrets the cluster lists, each once and without its JSON key, decrypt with the listed keys, and nothing else"
  }

  assert {
    condition = output.app_secrets == [
      { name = "DATABASE_URL", valueFrom = "arn:aws:secretsmanager:us-east-2:123456789012:secret:shop/api-AbCdEf:DATABASE_URL::" },
      { name = "DATABASE_PASSWORD", valueFrom = "arn:aws:secretsmanager:us-east-2:123456789012:secret:shop/api-AbCdEf:password::" },
      { name = "API_TOKEN", valueFrom = "arn:aws:ssm:us-east-2:123456789012:parameter/shop/token" },
    ]
    error_message = "The module must hand Ravion each secret's name and where it is read from, as listed"
  }

  assert {
    condition     = output.app_secrets_role_arn == aws_iam_role.app_secrets.arn
    error_message = "The module must hand Ravion the ARN of the secrets role"
  }
}

run "a_cluster_that_lists_only_parameters_grants_no_secrets_manager_read" {
  command = plan

  variables {
    secrets = [{ name = "API_TOKEN", value_from = "arn:aws:ssm:us-east-2:123456789012:parameter/shop/token" }]
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.app_secrets_read[0].policy).Statement == [
      { Sid = "ReadListedParameters", Action = ["ssm:GetParameter"], Effect = "Allow", Resource = ["arn:aws:ssm:us-east-2:123456789012:parameter/shop/token"] },
    ]
    error_message = "A list with parameters only must grant no Secrets Manager read"
  }
}
