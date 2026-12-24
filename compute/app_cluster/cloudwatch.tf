################################################################################
# CloudWatch Log Group for Router Tasks
################################################################################

resource "aws_cloudwatch_log_group" "router" {
  name              = "/ecs/${local.router_name}"
  retention_in_days = var.router_log_retention_days == 0 ? null : var.router_log_retention_days
  kms_key_id        = var.router_log_kms_key_id

  tags = merge(local.tags, {
    Name                   = "/ecs/${local.router_name}"
    (local.router_tag_key) = var.module_instance_id
  })
}
