################################################################################
# ECS Task Role for the Router
#
# Each ECS Fargate task of the App Cluster router runs as this role. It grants
# permission to publish request and wake metrics to CloudWatch in the
# Ravion/AppRouter namespace only, and serves as the IAM identity verified by
# Ravion via STS GetCallerIdentity during router enrollment.
################################################################################

resource "aws_iam_role" "router" {
  name = local.router_role_name
  path = "/"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
        Condition = {
          ArnLike = {
            "aws:SourceArn" = "arn:${data.aws_partition.current.partition}:ecs:${local.region}:${data.aws_caller_identity.current.account_id}:*"
          }
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })

  tags = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

# PutMetricData has no resource-level permissions: the namespace condition is
# the only scope it takes.
resource "aws_iam_role_policy" "router_metrics" {
  name = "publish-metrics"
  role = aws_iam_role.router.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action   = "cloudwatch:PutMetricData"
        Effect   = "Allow"
        Resource = "*"
        Condition = {
          StringEquals = {
            "cloudwatch:namespace" = "Ravion/AppRouter"
          }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy" "router_ecs_exec" {
  count = var.ecs_exec_enabled ? 1 : 0

  name = "ecs-exec"
  role = aws_iam_role.router.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel",
        ]
        Effect   = "Allow"
        Resource = "*"
      }
    ]
  })
}

################################################################################
# ECS Task Execution Role for the Router
#
# Used by the Fargate control plane to stream container logs to CloudWatch Logs
# and, when router_image points to a private ECR repository, to pull the image.
################################################################################

resource "aws_iam_role" "router_execution" {
  name = local.router_execution_role_name
  path = "/"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
        Condition = {
          ArnLike = {
            "aws:SourceArn" = "arn:${data.aws_partition.current.partition}:ecs:${local.region}:${data.aws_caller_identity.current.account_id}:*"
          }
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "router_execution" {
  name = "ecs-execution"
  role = aws_iam_role.router_execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid = "WriteRouterLogs"
          Action = [
            "logs:CreateLogStream",
            "logs:PutLogEvents",
          ]
          Effect = "Allow"
          Resource = [
            aws_cloudwatch_log_group.router.arn,
            "${aws_cloudwatch_log_group.router.arn}:*",
          ]
        }
      ],
      local.router_is_private_ecr ? [
        {
          Sid = "PullPrivateRouterImage"
          Action = [
            "ecr:GetAuthorizationToken",
            "ecr:BatchCheckLayerAvailability",
            "ecr:GetDownloadUrlForLayer",
            "ecr:BatchGetImage",
          ]
          Effect   = "Allow"
          Resource = "*"
        }
      ] : [],
    )
  })
}
