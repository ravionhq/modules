################################################################################
# Kubernetes Gateway API (AWS Load Balancer Controller v3)
#
# Installs the standard-channel Kubernetes Gateway API CRDs (v1.2.1) with
# helm.sh/resource-policy: keep and renders shared AWS Load Balancer Controller
# GatewayClass, LoadBalancerConfiguration, and Gateway resources (`public-alb`
# and/or `private-alb`). Coexists cleanly with Terraform-managed ALBs so
# existing clusters can adopt Gateway API + Argo Rollouts without downtime.
################################################################################

locals {
  gateway_api_public_cert_arn = (
    local.enable_ravion_domain && var.public_alb_creation_enabled
    ? ravion_aws_acm_certificate.cluster[0].arn
    : try(var.public_alb_certificate_arns[0], null)
  )

  gateway_api_private_cert_arn = (
    local.enable_ravion_domain && var.private_alb_creation_enabled
    ? ravion_aws_acm_certificate.cluster[0].arn
    : try(var.private_alb_certificate_arns[0], null)
  )

  gateway_api_gateways = concat(
    var.gateway_api_enabled && var.public_alb_creation_enabled ? [{
      name                      = "public-alb"
      scheme                    = "internet-facing"
      subnets                   = var.public_subnet_ids
      httpsEnabled              = var.public_alb_https_enabled
      defaultCertificateArn     = local.gateway_api_public_cert_arn
      sslPolicy                 = var.public_alb_ssl_policy
      idleTimeoutSeconds        = var.public_alb_idle_timeout
      deletionProtectionEnabled = var.load_balancer_deletion_protection_enabled
      wafv2AclArn               = var.public_alb_web_acl_arn
      tags                      = local.tags
    }] : [],
    var.gateway_api_enabled && var.private_alb_creation_enabled ? [{
      name                      = "private-alb"
      scheme                    = "internal"
      subnets                   = var.node_subnet_ids
      httpsEnabled              = var.private_alb_https_enabled
      defaultCertificateArn     = local.gateway_api_private_cert_arn
      sslPolicy                 = var.private_alb_ssl_policy
      idleTimeoutSeconds        = var.private_alb_idle_timeout
      deletionProtectionEnabled = var.load_balancer_deletion_protection_enabled
      wafv2AclArn               = null
      tags                      = local.tags
    }] : [],
  )
}

resource "helm_release" "gateway_api_crds" {
  count = var.gateway_api_enabled ? 1 : 0

  name      = "gateway-api-crds"
  namespace = var.gateway_api_namespace
  chart     = "${path.module}/charts/gateway-api-crds"
  version   = yamldecode(file("${path.module}/charts/gateway-api-crds/Chart.yaml")).version

  create_namespace = true
  upgrade_install  = true
  take_ownership   = true
}

resource "helm_release" "eks_gateway" {
  count = var.gateway_api_enabled ? 1 : 0

  name      = "eks-gateway"
  namespace = var.gateway_api_namespace
  chart     = "${path.module}/charts/eks-gateway"
  version   = yamldecode(file("${path.module}/charts/eks-gateway/Chart.yaml")).version

  create_namespace = true
  upgrade_install  = true
  wait             = true

  values = [yamlencode({
    gatewayClassName = "alb"
    gateways         = local.gateway_api_gateways
  })]

  depends_on = [
    helm_release.gateway_api_crds,
    helm_release.lb_controller,
  ]
}

# Discover the ALBs provisioned asynchronously by AWS Load Balancer Controller v3
# for each shared Gateway. Using plural aws_lbs returns an empty list on the
# initial apply before the controller finishes provisioning, avoiding a lookup
# failure and avoiding any dependency cycle with ravion_aws_acm_certificate.cluster.
data "aws_lbs" "public_gateway" {
  count = var.gateway_api_enabled && var.public_alb_creation_enabled ? 1 : 0

  tags = {
    "elbv2.k8s.aws/cluster" = var.cluster_name
    "gateway.k8s.aws/stack" = "${var.gateway_api_namespace}/public-alb"
  }
}

data "aws_lb" "public_gateway" {
  count = var.gateway_api_enabled && var.public_alb_creation_enabled && length(try(data.aws_lbs.public_gateway[0].arns, [])) > 0 ? 1 : 0

  arn = tolist(data.aws_lbs.public_gateway[0].arns)[0]
}

data "aws_lbs" "private_gateway" {
  count = var.gateway_api_enabled && var.private_alb_creation_enabled ? 1 : 0

  tags = {
    "elbv2.k8s.aws/cluster" = var.cluster_name
    "gateway.k8s.aws/stack" = "${var.gateway_api_namespace}/private-alb"
  }
}

data "aws_lb" "private_gateway" {
  count = var.gateway_api_enabled && var.private_alb_creation_enabled && length(try(data.aws_lbs.private_gateway[0].arns, [])) > 0 ? 1 : 0

  arn = tolist(data.aws_lbs.private_gateway[0].arns)[0]
}

locals {
  public_gateway_alb_dns_name  = one(data.aws_lb.public_gateway[*].dns_name)
  public_gateway_alb_zone_id   = one(data.aws_lb.public_gateway[*].zone_id)
  private_gateway_alb_dns_name = one(data.aws_lb.private_gateway[*].dns_name)
  private_gateway_alb_zone_id  = one(data.aws_lb.private_gateway[*].zone_id)

  gateway_ravion_alb_dns_name = var.public_alb_creation_enabled ? local.public_gateway_alb_dns_name : local.private_gateway_alb_dns_name
  gateway_ravion_alb_zone_id  = var.public_alb_creation_enabled ? local.public_gateway_alb_zone_id : local.private_gateway_alb_zone_id
}
