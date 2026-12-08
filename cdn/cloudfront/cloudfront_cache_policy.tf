# Cache policy for the default behavior when accept_header_cache_key_enabled is
# on: the AWS managed UseOriginCacheControlHeaders-QueryStrings policy
# (4cc15a8a-d715-48a4-82b8-cc0b614638fe), setting for setting, plus Accept.
#
# Origins that negotiate their representation on Accept (Markdown for agents,
# HTML for browsers) answer with `Vary: Accept`, which CloudFront ignores, so
# without Accept in the key one representation is served to every client.
#
# Host stays in the key, exactly as in the managed policy. Headers in the cache
# key are always forwarded to the origin, and with an origin request policy
# that drops Host (AllViewerExceptHostHeader, None) this is how a load balancer
# still sees the viewer Host its listener rules match on. rvn-cloudfront 1.2.0
# left Host out and took ALB-backed sites down with 503s (see
# local.accept_header_cache_key_host_included).
resource "aws_cloudfront_cache_policy" "accept_header" {
  count = var.accept_header_cache_key_enabled ? 1 : 0

  name = format(
    "%s-%s",
    substr(replace("${var.name}-accept", "/[^a-zA-Z0-9-_]/", "-"), 0, 110),
    substr(md5(var.name), 0, 8),
  )
  comment = "UseOriginCacheControlHeaders-QueryStrings plus Accept"

  min_ttl     = 0
  default_ttl = 0
  max_ttl     = 31536000

  parameters_in_cache_key_and_forwarded_to_origin {
    enable_accept_encoding_gzip   = true
    enable_accept_encoding_brotli = true

    headers_config {
      header_behavior = "whitelist"
      headers {
        items = local.accept_header_cache_key_headers
      }
    }

    cookies_config {
      cookie_behavior = "all"
    }

    query_strings_config {
      query_string_behavior = "all"
    }
  }

  lifecycle {
    # Attach the replacement (or the managed policy, when turned off) before
    # deleting this one: AWS refuses to delete a policy a behavior still uses.
    create_before_destroy = true

    precondition {
      condition     = !local.accept_header_cache_key_host_included || contains(local.accept_header_cache_key_headers, "host")
      error_message = "The Accept cache policy must include Host for non-S3 origins, or load balancer host rules stop matching when the origin request policy drops Host."
    }
  }
}
