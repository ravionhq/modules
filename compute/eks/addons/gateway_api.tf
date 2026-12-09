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
