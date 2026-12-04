################################################################################
# ACM Certificate
################################################################################

resource "aws_acm_certificate" "this" {
  region                    = var.region
  domain_name               = var.domains[0]
  subject_alternative_names = length(var.domains) > 1 ? slice(var.domains, 1, length(var.domains)) : null
  validation_method         = "DNS"

  # ECDSA P-384 until ACM issues ML-DSA certificates. A deliberate classical
  # exception: CloudFront, ALB, NLB and API Gateway all accept P-384, but none
  # accepts a post-quantum certificate yet. Changing this replaces the
  # certificate; the new one reuses the account's existing DNS validation CNAMEs.
  key_algorithm = "EC_secp384r1"

  lifecycle {
    create_before_destroy = true
  }

  tags = merge(local.tags, {
    Name = "${var.name}-certificate"
  })
}

################################################################################
# Certificate validation (optional wait for ISSUED)
################################################################################

resource "aws_acm_certificate_validation" "this" {
  count = var.certificate_validation_wait_enabled ? 1 : 0

  region          = var.region
  certificate_arn = aws_acm_certificate.this.arn

  validation_record_fqdns = local.create_route53_records ? [for r in aws_route53_record.validation : r.fqdn] : [for dvo in aws_acm_certificate.this.domain_validation_options : dvo.resource_record_name]
}
