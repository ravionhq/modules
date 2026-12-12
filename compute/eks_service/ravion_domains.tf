################################################################################
# Ravion-managed service domains
################################################################################
# Wired when cluster_parent_fqdn is set (piped from the EKS add-ons module). The service
# serves the normalized `domains` list followed by the default Ravion domain when
# ravion_domain_enabled is true. Each effective domain is classified by whether
# the cluster wildcard cert covers it:
#
#   - wildcard-covered (<leaf>.<apex>, exactly one label under the cluster apex):
#     nests under the cluster wildcard cert via SNI. No per-service cert, and no
#     per-domain DNS record — the cluster's `*.<apex>` ALIAS already routes it.
#   - custom (anything else — external FQDNs, or names deeper than one label
#     under the apex the wildcard can't cover): covered by ONE per-service
#     instance ACM cert (<=10 SANs) attached to the cluster listener, plus a
#     routing record the customer adds.

locals {
  ravion_managed = var.cluster_parent_fqdn != null && var.cluster_parent_fqdn != ""
  apex           = local.ravion_managed ? lower(var.cluster_parent_fqdn) : ""

  auto_fqdn = local.ravion_managed ? lower(trimsuffix(trimspace("${coalesce(var.ravion_domain_name, var.module_instance_given_id, var.name)}.${local.apex}"), ".")) : ""

  # Custom domains come first so the first one stays the primary address.
  # distinct preserves first-entry order and drops the default Ravion domain when
  # it is also listed as a custom domain.
  normalized_domains = local.ravion_managed ? distinct([
    for d in var.domains :
    lower(trimsuffix(trimspace(d), ".")) if trimsuffix(trimspace(d), ".") != ""
  ]) : []
  effective_domains = local.ravion_managed ? distinct(concat(
    local.normalized_domains,
    var.ravion_domain_enabled ? [local.auto_fqdn] : [],
  )) : []

  # Per-entry classification. wildcard-covered = "<leaf>.<apex>" with a non-empty
  # single label below the apex (the only shape the `*.<apex>` cert + ALIAS
  # cover). The non-empty-leaf guard keeps a malformed ".<apex>" out of the
  # wildcard bucket (an empty leaf would produce an invalid ALB host header).
  wildcard_covered = [
    for d in local.effective_domains : d
    if endswith(d, ".${local.apex}") && length(trimsuffix(d, ".${local.apex}")) > 0 && !strcontains(trimsuffix(d, ".${local.apex}"), ".")
  ]
  custom_domains = [
    for d in local.effective_domains : d
    if !(endswith(d, ".${local.apex}") && length(trimsuffix(d, ".${local.apex}")) > 0 && !strcontains(trimsuffix(d, ".${local.apex}"), "."))
  ]

  # Domains under the cluster apex that are NOT a single-label `<leaf>.<apex>`:
  # the bare apex itself, or a name more than one label deep. The `*.<apex>`
  # wildcard cert covers exactly one label, and the customer cannot add records
  # to the Ravion-managed zone, so these can never be satisfied — they fall into
  # custom_domains today and would silently emit a per-service cert + an
  # unwritable routing record. Fail the plan instead (the server-side
  # RejectCustomDomainUnderApex is the same backstop for direct-API callers).
  invalid_apex_domains = [
    for d in local.custom_domains : d
    if d == local.apex || endswith(d, ".${local.apex}")
  ]
  invalid_apex_domains_msg = join(", ", local.invalid_apex_domains)

  # All of this service's hostnames route to its target group. AWS ALB allows at
  # most 5 values in a single rule condition, so the host headers are split into
  # chunks of <=5 — one aws_lb_listener_rule per chunk (see below), each with its
  # own derived priority. (chunklist([], 5) == [], handled by the rule's guard.)
  # When Gateway API routing is active, custom domains route to the Gateway ALB;
  # legacy Terraform ALB rules stay only for wildcard-covered hostnames while
  # the cluster wildcard still points at the Terraform ALB.
  ravion_host_headers        = local.effective_domains
  ravion_legacy_host_headers = local.gateway_alb_ready ? (local.wildcard_needs_legacy_alb ? local.wildcard_covered : []) : local.ravion_host_headers
  ravion_host_header_chunks  = chunklist(local.ravion_legacy_host_headers, 5)

  custom_domain_target_dns_name = local.gateway_alb_ready ? var.gateway_alb_dns_name : var.cluster_alb_dns_name
  custom_domain_target_zone_id  = local.gateway_alb_ready ? var.gateway_alb_zone_id : var.cluster_alb_zone_id

  # Base listener-rule priority. When ravion_listener_rule_priority is 0 (the
  # default) it is derived from sha256(name) using 12 hex chars (~48 bits) so the
  # collision probability stays low across many services sharing the cluster
  # listener; mod 48000 (instead of 49000) leaves headroom below the ALB max of
  # 50000 for the per-chunk offset (priority = base + chunk index). On a residual
  # collision ("priority already in use") set ravion_listener_rule_priority
  # explicitly to a free value.
  ravion_priority = var.ravion_listener_rule_priority > 0 ? var.ravion_listener_rule_priority : ((parseint(substr(sha256(var.name), 0, 12), 16) % 48000) + 1000)

  ravion_target_group_arn = one(aws_lb_target_group.this[*].arn)
}

# Wildcard-covered domains, including the fallback when used: nest under the
# cluster wildcard. No per-service cert; the cluster `*.<apex>` ALIAS routes them.
# Parent-apex authorization (may this service nest under that apex?) runs
# automatically in the provider's ModifyPlan; the control plane enforces the
# same rule at apply against a signed token claim (Dns:PARENT_APEX_UNAUTHORIZED).
resource "ravion_domain" "wildcard" {
  for_each = toset(local.wildcard_covered)

  name               = trimsuffix(each.value, ".${local.apex}")
  module_instance_id = var.module_instance_id
  parent_domain_name = local.apex

  lifecycle {
    precondition {
      condition     = var.module_instance_id != null && var.module_instance_id != ""
      error_message = "module_instance_id (minst_*) is required for Ravion-managed domains. Inside a stack run the runner injects TF_VAR_module_instance_id; set it explicitly for external runs."
    }
  }
}

# Per-service certificate covering the custom (non-wildcard) domains (<=10 SANs),
# attached to the cluster listener via Ravion.
resource "ravion_aws_acm_certificate" "svc" {
  count = length(local.custom_domains) > 0 ? 1 : 0

  domains            = local.custom_domains
  module_instance_id = var.module_instance_id
  aws_account_id     = var.ravion_aws_account_id
  aws_region         = coalesce(var.ravion_aws_region, local.region)
  # When Gateway API routing is active, AWS Load Balancer Controller
  # auto-discovers matching ACM certificates from HTTPRoute hostnames, so
  # target_arn is omitted. Before the Gateway ALB is ready, keep attaching to
  # the Terraform ALB HTTPS listener so custom domains keep serving TLS.
  target_arn = local.gateway_alb_ready ? null : var.cluster_https_listener_arn

  lifecycle {
    precondition {
      condition     = length(local.invalid_apex_domains) == 0
      error_message = "Domains under the cluster apex must be a single label that rides the cluster wildcard, like checkout.${local.apex}. These entries are the bare apex or more than one label deep, so the wildcard certificate does not cover them and their routing record would have to live in the Ravion-managed zone (which you cannot edit): ${local.invalid_apex_domains_msg}. Use a single-label name under the apex, or a domain in a DNS zone you control."
    }
    precondition {
      condition     = length(local.custom_domains) == 0 || (var.ravion_aws_account_id != null && var.ravion_aws_account_id != "")
      error_message = "ravion_aws_account_id is required when the domains list includes a custom (non-wildcard) domain."
    }
    precondition {
      condition     = local.gateway_alb_ready || length(local.custom_domains) == 0 || (var.cluster_https_listener_arn != null && var.cluster_https_listener_arn != "")
      error_message = "cluster_https_listener_arn is required when the domains list includes a custom (non-wildcard) domain."
    }
    precondition {
      condition     = length(local.custom_domains) <= 10
      error_message = "A service may declare at most 10 custom (non-wildcard) domains (one cert per service)."
    }
    precondition {
      condition     = length(local.custom_domains) == 0 || (var.module_instance_id != null && var.module_instance_id != "")
      error_message = "module_instance_id (minst_*) is required when the domains list includes a custom (non-wildcard) domain. Inside a stack run the runner injects TF_VAR_module_instance_id; set it explicitly for external runs."
    }
  }
}

# Routing records the customer must add for each custom domain (one per FQDN).
# Points at the Gateway-managed ALB once Gateway API routing is ready, otherwise
# at the Terraform-owned cluster ALB.
resource "ravion_domain" "custom" {
  for_each = toset(local.custom_domains)

  name               = each.value
  module_instance_id = var.module_instance_id
  target_dns_name    = local.custom_domain_target_dns_name
  target_zone_id     = local.custom_domain_target_zone_id

  lifecycle {
    # Mirror of the sibling cert's cluster_https_listener_arn guard: without a
    # routing target the API happily creates a domain row that never resolves —
    # a silent production failure instead of a plan-time message.
    precondition {
      condition     = local.custom_domain_target_dns_name != null && local.custom_domain_target_dns_name != "" && local.custom_domain_target_zone_id != null && local.custom_domain_target_zone_id != ""
      error_message = "cluster_alb_dns_name and cluster_alb_zone_id (or gateway_alb_dns_name and gateway_alb_zone_id when Gateway API is enabled) are required when the domains list includes a custom (non-wildcard) domain — they are the routing target its CNAME points at."
    }
    precondition {
      condition     = var.module_instance_id != null && var.module_instance_id != ""
      error_message = "module_instance_id (minst_*) is required for Ravion-managed domains. Inside a stack run the runner injects TF_VAR_module_instance_id; set it explicitly for external runs."
    }
  }
}

# One listener rule per chunk of <=5 host headers (AWS ALB's per-condition value
# quota), together routing all of this service's hostnames to its target group.
# Each chunk gets its own priority (base + chunk index).
resource "aws_lb_listener_rule" "ravion" {
  for_each = local.enable_load_balancer && local.ravion_managed && length(local.ravion_legacy_host_headers) > 0 ? {
    for idx, chunk in local.ravion_host_header_chunks : idx => chunk
  } : {}

  listener_arn = var.cluster_https_listener_arn
  priority     = local.ravion_priority + tonumber(each.key)

  condition {
    host_header {
      values = each.value
    }
  }

  action {
    type             = "forward"
    target_group_arn = local.ravion_target_group_arn
  }

  tags = merge(local.tags, {
    Name = "${var.name}-rule-${each.key}"
  })

  lifecycle {
    # A Ravion-managed service forwards its hostnames to its own target group, so
    # it needs a listener_arn that creates one. Without it ravion_target_group_arn
    # is null, which would otherwise surface as a cryptic provider-side
    # "target_group_arn must not be empty" at apply.
    precondition {
      condition     = !local.ravion_managed || local.enable_load_balancer
      error_message = "A Ravion-managed service (cluster_parent_fqdn set) requires listener_arn so its hostnames have a target group to forward to."
    }
    precondition {
      condition     = var.cluster_https_listener_arn != null && var.cluster_https_listener_arn != ""
      error_message = "cluster_https_listener_arn is required when cluster_parent_fqdn is set."
    }
  }
}
