# NLB cross-zone load balancing default tests
#
# Both public and private NLBs enable cross-zone load balancing by default so
# services whose targets run in fewer availability zones than the NLB ENIs
# remain reachable, while still allowing callers to opt out explicitly.
#
# Run with: tofu test -filter=tests/nlb_cross_zone.tftest.hcl

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_region" {
    defaults = { id = "us-east-1", name = "us-east-1", region = "us-east-1" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
}

mock_provider "ravion" {}

variables {
  name                = "test-cluster"
  vpc_id              = "vpc-12345678"
  private_subnet_ids  = ["subnet-private1", "subnet-private2"]
  public_subnet_ids   = ["subnet-public1", "subnet-public2"]
  public_nlb_enabled  = true
  private_nlb_enabled = true
}

run "nlbs_enable_cross_zone_load_balancing_by_default" {
  command = plan

  assert {
    condition     = module.public_nlb[0].cross_zone_load_balancing_enabled == true && module.private_nlb[0].cross_zone_load_balancing_enabled == true
    error_message = "Both public and private NLBs must enable cross-zone load balancing by default."
  }
}

run "nlbs_allow_disabling_cross_zone_load_balancing" {
  command = plan

  variables {
    public_nlb_cross_zone_load_balancing_enabled  = false
    private_nlb_cross_zone_load_balancing_enabled = false
  }

  assert {
    condition     = module.public_nlb[0].cross_zone_load_balancing_enabled == false && module.private_nlb[0].cross_zone_load_balancing_enabled == false
    error_message = "Both public and private NLBs must allow explicitly disabling cross-zone load balancing."
  }
}
