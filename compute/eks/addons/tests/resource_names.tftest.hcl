# Every resource the add-ons create is named off one slug that defaults to the
# cluster name: <cluster>-pub / <cluster>-priv is exactly what the ECS cluster
# module names its own, so a same-named ECS cluster in the account makes the
# add-ons apply fail on a duplicate security group. `name` moves every name at
# once while cluster_name keeps addressing the cluster.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-2" }
  }
  # Pod Identity associations validate the role ARN they are handed.
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  # Listeners validate the load balancer ARN they are handed.
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-2:123456789012:loadbalancer/app/mock/0123456789abcdef" }
  }
  mock_data "aws_eks_cluster" {
    defaults = {
      arn                   = "arn:aws:eks:us-east-2:123456789012:cluster/test-cluster"
      endpoint              = "https://mock.eks.amazonaws.com"
      certificate_authority = [{ data = "bW9jay1jYQ==" }]
      vpc_config = [{
        vpc_id                    = "vpc-12345678"
        cluster_security_group_id = "sg-12345678"
        control_plane_egress_mode = ""
        endpoint_private_access   = true
        endpoint_public_access    = false
        public_access_cidrs       = []
        security_group_ids        = []
        subnet_ids                = []
      }]
    }
  }
}
mock_provider "helm" {}
mock_provider "ravion" {}

variables {
  traces_destinations          = []
  ebs_csi_driver_enabled       = false
  cluster_name                 = "test-cluster"
  region                       = "us-east-2"
  cluster_security_group_id    = "sg-12345678"
  public_subnet_ids            = ["subnet-0a", "subnet-0b"]
  node_subnet_ids              = ["subnet-1a", "subnet-1b"]
  public_alb_creation_enabled  = true
  private_alb_creation_enabled = true
  public_nlb_creation_enabled  = true
  private_nlb_creation_enabled = true
  karpenter_enabled            = false
  eso_enabled                  = true
  eso_allowed_namespaces       = ["apps"]
  logs_providers               = []
  metrics_providers            = []
  ravion_operator_enabled      = false
}

run "names_default_to_the_cluster_name" {
  command = plan

  assert {
    condition     = module.public_alb[0].security_group_name == "test-cluster-pub-alb" && module.public_alb[0].load_balancer_name == "test-cluster-pub"
    error_message = "Without a name the public ALB and its security group must keep the <cluster>-pub names."
  }
  assert {
    condition     = module.private_alb[0].load_balancer_name == "test-cluster-priv"
    error_message = "Without a name the private ALB must keep the <cluster>-priv name."
  }
  assert {
    condition     = module.public_nlb[0].load_balancer_name == "test-cluster-pub-nlb" && module.private_nlb[0].load_balancer_name == "test-cluster-priv-nlb"
    error_message = "Without a name the NLBs must keep the <cluster>-pub-nlb and <cluster>-priv-nlb names."
  }
  assert {
    condition     = module.external_secrets_role[0].role_name == "test-cluster-external-secrets"
    error_message = "Without a name the Pod Identity roles must keep the <cluster>-* names."
  }
}

run "name_moves_every_load_balancer_security_group_and_role" {
  command = plan
  variables {
    name = "test-cluster-eks"
  }

  assert {
    condition     = module.public_alb[0].load_balancer_name == "test-cluster-eks-pub" && module.public_alb[0].security_group_name == "test-cluster-eks-pub-alb"
    error_message = "The name must rename the public ALB and its security group together."
  }
  assert {
    condition     = module.private_alb[0].load_balancer_name == "test-cluster-eks-priv" && module.private_alb[0].security_group_name == "test-cluster-eks-priv-alb"
    error_message = "The name must rename the private ALB and its security group together."
  }
  assert {
    condition     = module.public_nlb[0].load_balancer_name == "test-cluster-eks-pub-nlb" && module.private_nlb[0].load_balancer_name == "test-cluster-eks-priv-nlb"
    error_message = "The name must rename both NLBs."
  }
  assert {
    condition     = module.external_secrets_role[0].role_name == "test-cluster-eks-external-secrets"
    error_message = "The name must rename the Pod Identity roles too."
  }
  assert {
    condition     = aws_eks_pod_identity_association.external_secrets[0].cluster_name == "test-cluster"
    error_message = "The name must not change how the cluster is addressed."
  }
}

run "name_too_long_for_the_nlb_name_is_rejected" {
  command = plan
  variables {
    name = "a-prefix-that-is-24-chars"
  }
  expect_failures = [var.name]
}

run "public_alb_without_web_acl_skips_waf_association" {
  command = plan

  assert {
    condition     = module.public_alb[0].web_acl_arn == null
    error_message = "The public ALB must not be associated with a WAF web ACL when public_alb_web_acl_arn is unset."
  }
}

run "public_alb_web_acl_arn_associates_waf" {
  command = plan
  variables {
    public_alb_web_acl_arn = "arn:aws:wafv2:us-east-2:123456789012:regional/webacl/test/12345678-1234-1234-1234-123456789012"
  }

  assert {
    condition     = module.public_alb[0].web_acl_arn == "arn:aws:wafv2:us-east-2:123456789012:regional/webacl/test/12345678-1234-1234-1234-123456789012"
    error_message = "Setting public_alb_web_acl_arn must associate that WAF web ACL with the public ALB."
  }
}

run "shared_albs_alarm_on_unhealthy_targets" {
  command = plan
  variables {
    load_balancer_alarm_actions    = ["arn:aws:sns:us-east-2:123456789012:alerts"]
    load_balancer_alarm_ok_actions = ["arn:aws:sns:us-east-2:123456789012:recovered"]
  }

  assert {
    condition     = contains(keys(module.public_alb[0].cloudwatch_alarm_arns), "unhealthy_hosts") && contains(keys(module.private_alb[0].cloudwatch_alarm_arns), "unhealthy_hosts")
    error_message = "Both shared ALBs must alarm on unhealthy targets."
  }

  assert {
    condition     = one(module.public_alb[0].cloudwatch_alarm_notification_actions.alarm) == "arn:aws:sns:us-east-2:123456789012:alerts" && one(module.private_alb[0].cloudwatch_alarm_notification_actions.alarm) == "arn:aws:sns:us-east-2:123456789012:alerts"
    error_message = "Both shared ALBs' alarms must notify load_balancer_alarm_actions when they fire."
  }

  assert {
    condition     = one(module.public_alb[0].cloudwatch_alarm_notification_actions.ok) == "arn:aws:sns:us-east-2:123456789012:recovered" && one(module.private_alb[0].cloudwatch_alarm_notification_actions.ok) == "arn:aws:sns:us-east-2:123456789012:recovered"
    error_message = "Both shared ALBs' alarms must notify load_balancer_alarm_ok_actions when they recover."
  }
}

run "load_balancer_alarm_actions_must_be_arns" {
  command = plan
  variables {
    load_balancer_alarm_actions = ["alerts"]
  }
  expect_failures = [var.load_balancer_alarm_actions]
}

run "shared_nlbs_enable_cross_zone_load_balancing_by_default" {
  command = plan

  assert {
    condition     = module.public_nlb[0].cross_zone_load_balancing_enabled == true && module.private_nlb[0].cross_zone_load_balancing_enabled == true
    error_message = "Both shared NLBs must enable cross-zone load balancing by default."
  }
}

run "shared_nlbs_allow_disabling_cross_zone_load_balancing" {
  command = plan
  variables {
    public_nlb_cross_zone_load_balancing_enabled  = false
    private_nlb_cross_zone_load_balancing_enabled = false
  }

  assert {
    condition     = module.public_nlb[0].cross_zone_load_balancing_enabled == false && module.private_nlb[0].cross_zone_load_balancing_enabled == false
    error_message = "Both shared NLBs must allow explicitly disabling cross-zone load balancing."
  }
}
