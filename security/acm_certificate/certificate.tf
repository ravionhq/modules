################################################################################
# ACM Certificate
################################################################################

# ECDSA P-384 until ACM issues ML-DSA certificates. A deliberate classical
# exception: CloudFront, ALB, NLB and API Gateway all accept P-384, but none
# accepts a post-quantum certificate yet.
resource "aws_acm_certificate" "p384" {
  region                    = var.region
  domain_name               = var.domains[0]
  subject_alternative_names = length(var.domains) > 1 ? slice(var.domains, 1, length(var.domains)) : null
  validation_method         = "DNS"
  key_algorithm             = "EC_secp384r1"

  lifecycle {
    create_before_destroy = true
  }

  tags = merge(local.tags, {
    Name = "${var.name}-certificate"
  })
}

# The certificate from 1.2.0 and earlier (RSA 2048, or P-384 on 1.2.0) leaves
# state without being deleted. Deleting it in the same apply would fail while a
# load balancer or CloudFront distribution in another stack still uses it, and
# Ravion starts that stack's run only after this one succeeds. Delete the old
# certificate in ACM once its consumers use the new certificate_arn.
removed {
  from = aws_acm_certificate.this

  lifecycle {
    destroy = false
  }
}

################################################################################
# Certificate validation (optional wait for ISSUED)
################################################################################

resource "aws_acm_certificate_validation" "this" {
  count = var.certificate_validation_wait_enabled ? 1 : 0

  region          = var.region
  certificate_arn = aws_acm_certificate.p384.arn

  validation_record_fqdns = local.create_route53_records ? [for r in aws_route53_record.validation : r.fqdn] : [for dvo in aws_acm_certificate.p384.domain_validation_options : dvo.resource_record_name]
}
