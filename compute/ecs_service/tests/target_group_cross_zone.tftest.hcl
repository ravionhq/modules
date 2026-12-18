################################################################################
# Target group cross-zone load balancing
#
# load_balancing_cross_zone_enabled lets an NLB service inherit the load
# balancer's setting ("use_load_balancer_configuration") or override it to
# "true" or "false" across all target groups created for its listeners.
################################################################################

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }
  mock_data "aws_region" {
    defaults = {
      id     = "us-east-1"
      name   = "us-east-1"
      region = "us-east-1"
    }
  }
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
  mock_data "aws_vpc" {
    defaults = {
      cidr_block = "10.0.0.0/16"
    }
  }
  mock_data "aws_lb_listener" {
    defaults = {
      load_balancer_arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/app/mock-alb/1234567890123456"
    }
  }
  mock_data "aws_lb" {
    defaults = {
      dns_name = "mock-nlb-1234567890.us-east-1.elb.amazonaws.com"
      zone_id  = "Z35SXDOTRQ7X7K"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/mock-role"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/mock-tg/1234567890123456"
      arn_suffix = "targetgroup/mock-tg/1234567890123456"
    }
  }
  mock_resource "aws_lb_listener_rule" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:listener-rule/app/mock-alb/1234567890123456/1234567890123456/1234567890123456"
    }
  }
  mock_resource "aws_lb_listener" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/net/mock-nlb/1234567890123456/1234567890123456"
    }
  }
}

mock_provider "ravion" {}

variables {
  name        = "my-tcp-svc"
  vpc_id      = "vpc-12345678"
  subnet_ids  = ["subnet-1a2b3c4d", "subnet-5e6f7g8h"]
  cluster_arn = "arn:aws:ecs:us-east-1:123456789012:cluster/test-cluster"
}

run "nlb_target_groups_enable_cross_zone_across_all_listeners" {
  command = plan

  variables {
    deployment_type                   = "rolling"
    container_port                    = 5000
    load_balancer_security_group_id   = "sg-12345678"
    load_balancer_ingress_cidr_blocks = ["0.0.0.0/0"]
    load_balancer_attachment = {
      target_group = {
        port                              = 5000
        protocol                          = "TCP"
        load_balancing_cross_zone_enabled = "true"
      }
      nlb_listeners = [
        {
          nlb_arn         = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/my-nlb/1234567890123456"
          port            = 5000
          protocol        = "TCP"
          container_port  = 5000
          target_protocol = "TCP"
        },
        {
          nlb_arn         = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/my-nlb/1234567890123456"
          port            = 5443
          protocol        = "TLS"
          container_port  = 5443
          target_protocol = "TLS"
          certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/12345678-1234-1234-1234-123456789012"
        },
        {
          nlb_arn         = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/my-nlb/1234567890123456"
          port            = 5353
          protocol        = "UDP"
          container_port  = 5353
          target_protocol = "UDP"
        },
      ]
    }
  }

  assert {
    condition     = aws_lb_target_group.tg_1[0].load_balancing_cross_zone_enabled == "true" && aws_lb_target_group.nlb_additional["5443"].load_balancing_cross_zone_enabled == "true" && aws_lb_target_group.nlb_additional["5353"].load_balancing_cross_zone_enabled == "true"
    error_message = "Every NLB listener target group must set load_balancing_cross_zone_enabled to 'true' when enabled."
  }
}

run "nlb_target_group_disable_cross_zone" {
  command = plan

  variables {
    deployment_type                   = "rolling"
    container_port                    = 5000
    load_balancer_security_group_id   = "sg-12345678"
    load_balancer_ingress_cidr_blocks = ["0.0.0.0/0"]
    load_balancer_attachment = {
      target_group = {
        port                              = 5000
        protocol                          = "TCP"
        load_balancing_cross_zone_enabled = "false"
      }
      nlb_listeners = [
        {
          nlb_arn         = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/my-nlb/1234567890123456"
          port            = 5000
          protocol        = "TCP"
          container_port  = 5000
          target_protocol = "TCP"
        },
      ]
    }
  }

  assert {
    condition     = aws_lb_target_group.tg_1[0].load_balancing_cross_zone_enabled == "false"
    error_message = "NLB target group must set load_balancing_cross_zone_enabled to 'false' when disabled."
  }
}

run "nlb_target_group_inherit_load_balancer_configuration" {
  command = plan

  variables {
    deployment_type                   = "rolling"
    container_port                    = 5000
    load_balancer_security_group_id   = "sg-12345678"
    load_balancer_ingress_cidr_blocks = ["0.0.0.0/0"]
    load_balancer_attachment = {
      target_group = {
        port                              = 5000
        protocol                          = "TCP"
        load_balancing_cross_zone_enabled = "use_load_balancer_configuration"
      }
      nlb_listeners = [
        {
          nlb_arn         = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/my-nlb/1234567890123456"
          port            = 5000
          protocol        = "TCP"
          container_port  = 5000
          target_protocol = "TCP"
        },
      ]
    }
  }

  assert {
    condition     = aws_lb_target_group.tg_1[0].load_balancing_cross_zone_enabled == "use_load_balancer_configuration"
    error_message = "NLB target group must support 'use_load_balancer_configuration' to inherit the NLB setting."
  }
}

run "nlb_target_group_unset_cross_zone_keeps_default" {
  command = plan

  variables {
    deployment_type                   = "rolling"
    container_port                    = 5000
    load_balancer_security_group_id   = "sg-12345678"
    load_balancer_ingress_cidr_blocks = ["0.0.0.0/0"]
    load_balancer_attachment = {
      target_group = {
        port     = 5000
        protocol = "TCP"
      }
      nlb_listeners = [
        {
          nlb_arn         = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/my-nlb/1234567890123456"
          port            = 5000
          protocol        = "TCP"
          container_port  = 5000
          target_protocol = "TCP"
        },
      ]
    }
  }

  assert {
    condition     = length(aws_lb_target_group.tg_1) == 1
    error_message = "NLB target group must plan cleanly when load_balancing_cross_zone_enabled is omitted."
  }
}

run "null_load_balancer_attachment_plans_cleanly" {
  command = plan

  variables {
    deployment_type          = "rolling"
    load_balancer_attachment = null
  }

  assert {
    condition     = length(aws_lb_target_group.tg_1) == 0
    error_message = "Services without a load balancer attachment must pass cross-zone validation."
  }
}

run "rejects_invalid_cross_zone_value" {
  command = plan

  variables {
    deployment_type                   = "rolling"
    container_port                    = 5000
    load_balancer_security_group_id   = "sg-12345678"
    load_balancer_ingress_cidr_blocks = ["0.0.0.0/0"]
    load_balancer_attachment = {
      target_group = {
        port                              = 5000
        protocol                          = "TCP"
        load_balancing_cross_zone_enabled = "enabled"
      }
      nlb_listeners = [
        {
          nlb_arn         = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/my-nlb/1234567890123456"
          port            = 5000
          protocol        = "TCP"
          container_port  = 5000
          target_protocol = "TCP"
        },
      ]
    }
  }

  expect_failures = [var.load_balancer_attachment]
}
