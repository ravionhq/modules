################################################################################
# Bucket
################################################################################

resource "google_storage_bucket" "this" {
  name                        = var.name
  location                    = local.location
  storage_class               = var.storage_class
  uniform_bucket_level_access = true
  public_access_prevention    = var.public_access_prevention
  requester_pays              = var.requester_pays_enabled
  force_destroy               = var.force_destroy_enabled

  # The provider plans to replace the bucket when a locked policy is unlocked
  # or removed in config. PREVENT, which the provider reads from state, makes
  # that delete fail instead of deleting and recreating the bucket.
  deletion_policy = var.retention_policy_lock_enabled ? "PREVENT" : "DELETE"

  dynamic "custom_placement_config" {
    for_each = length(local.dual_region_places) > 0 ? [1] : []

    content {
      data_locations = local.dual_region_places
    }
  }

  # Always set, so turning Autoclass off changes enabled instead of removing
  # the block; the provider ignores a disabled block on a bucket that never
  # had Autoclass.
  autoclass {
    enabled                = var.autoclass_enabled
    terminal_storage_class = var.autoclass_enabled ? var.autoclass_terminal_storage_class : null
  }

  versioning {
    enabled = var.versioning_enabled
  }

  # Always set: without the block the provider keeps whatever the server has.
  soft_delete_policy {
    retention_duration_seconds = var.soft_delete_retention_days * 86400
  }

  dynamic "retention_policy" {
    for_each = var.retention_period_days == null ? [] : [1]

    content {
      retention_period = tostring(var.retention_period_days * 86400)
      is_locked        = var.retention_policy_lock_enabled
    }
  }

  # The provider drops a zero age, days_since_noncurrent_time, or
  # days_since_custom_time unless its send_*_if_zero flag is set.
  dynamic "lifecycle_rule" {
    for_each = var.lifecycle_rules

    content {
      action {
        type          = lifecycle_rule.value.action
        storage_class = lifecycle_rule.value.storage_class
      }

      condition {
        age                                     = lifecycle_rule.value.age
        send_age_if_zero                        = lifecycle_rule.value.age == 0
        days_since_noncurrent_time              = lifecycle_rule.value.days_since_noncurrent_time
        send_days_since_noncurrent_time_if_zero = lifecycle_rule.value.days_since_noncurrent_time == 0
        days_since_custom_time                  = lifecycle_rule.value.days_since_custom_time
        send_days_since_custom_time_if_zero     = lifecycle_rule.value.days_since_custom_time == 0
        num_newer_versions                      = lifecycle_rule.value.num_newer_versions
        with_state                              = lifecycle_rule.value.with_state
        matches_prefix                          = lifecycle_rule.value.matches_prefix
        matches_suffix                          = lifecycle_rule.value.matches_suffix
        matches_storage_class                   = lifecycle_rule.value.matches_storage_class
      }
    }
  }

  dynamic "cors" {
    for_each = var.cors_rules

    content {
      origin          = cors.value.origins
      method          = cors.value.methods
      response_header = cors.value.response_headers
      max_age_seconds = cors.value.max_age_seconds
    }
  }

  dynamic "encryption" {
    for_each = var.kms_key_name == null ? [] : [1]

    content {
      default_kms_key_name = var.kms_key_name
    }
  }

  dynamic "logging" {
    for_each = var.access_log_bucket == null ? [] : [1]

    content {
      log_bucket        = var.access_log_bucket
      log_object_prefix = var.access_log_object_prefix
    }
  }

  lifecycle {
    precondition {
      condition     = local.kms_key_location == null || lower(coalesce(local.kms_key_location, "-")) == local.kms_key_required_location
      error_message = "The KMS key is in ${coalesce(local.kms_key_location, "-")}, but a bucket in ${local.location} needs a key in ${local.kms_key_required_location}."
    }
  }

  depends_on = [google_project_service.storage]
}
