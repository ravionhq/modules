# GCS bucket module tests — run from module root: tofu test

mock_provider "google" {}

variables {
  project_id = "acme-data-123"
  region     = "us-central1"
  name       = "acme-app-uploads"
}

################################################################################
# Defaults
################################################################################

run "defaults" {
  command = plan

  assert {
    condition     = google_storage_bucket.this.name == "acme-app-uploads" && google_storage_bucket.this.location == "US-CENTRAL1"
    error_message = "The bucket should be regional in the provider region by default."
  }

  assert {
    condition = (
      google_storage_bucket.this.uniform_bucket_level_access &&
      google_storage_bucket.this.public_access_prevention == "enforced"
    )
    error_message = "Uniform bucket-level access should be on and public access prevention enforced."
  }

  assert {
    condition = (
      google_storage_bucket.this.storage_class == "STANDARD" &&
      google_storage_bucket.this.autoclass[0].enabled == false
    )
    error_message = "The bucket should be Standard storage with Autoclass sent as off."
  }

  assert {
    condition = (
      google_storage_bucket.this.versioning[0].enabled &&
      google_storage_bucket.this.soft_delete_policy[0].retention_duration_seconds == 604800
    )
    error_message = "Versioning should be on and soft delete should keep objects for 7 days."
  }

  assert {
    condition = (
      length(google_storage_bucket.this.retention_policy) == 0 &&
      length(google_storage_bucket.this.lifecycle_rule) == 0 &&
      length(google_storage_bucket.this.cors) == 0 &&
      length(google_storage_bucket.this.encryption) == 0 &&
      length(google_storage_bucket.this.logging) == 0 &&
      length(google_storage_bucket.this.custom_placement_config) == 0
    )
    error_message = "Retention, lifecycle rules, CORS, CMEK, access logs, and custom placement should be off by default."
  }

  assert {
    condition = (
      google_storage_bucket.this.force_destroy == false &&
      google_storage_bucket.this.requester_pays == false &&
      google_storage_bucket.this.deletion_policy == "DELETE"
    )
    error_message = "Force destroy and requester pays should be off, and the bucket deletable."
  }

  assert {
    condition     = length(google_storage_bucket_iam_member.this) == 0
    error_message = "No IAM grants should be made by default."
  }

  assert {
    condition     = google_project_service.storage.service == "storage.googleapis.com" && google_project_service.storage.disable_on_destroy == false
    error_message = "The Cloud Storage API should be enabled and left enabled on destroy."
  }

  assert {
    condition     = local.labels == { managed-by = "terraform", module = "storage-gcs-bucket" }
    error_message = "The bucket should carry the module's default labels."
  }

  assert {
    condition     = output.project_id == "acme-data-123" && output.name == "acme-app-uploads" && output.location == "US-CENTRAL1"
    error_message = "The outputs should name the bucket's project, name, and location."
  }
}

################################################################################
# Location
################################################################################

run "multi_region" {
  command = plan

  variables {
    location_type = "multi-region"
    location      = "eu"
  }

  assert {
    condition     = google_storage_bucket.this.location == "EU" && length(google_storage_bucket.this.custom_placement_config) == 0
    error_message = "A multi-region bucket should use the multi-region code without custom placement."
  }
}

run "predefined_dual_region" {
  command = plan

  variables {
    location_type = "dual-region"
    location      = "NAM4"
  }

  assert {
    condition     = google_storage_bucket.this.location == "NAM4" && length(google_storage_bucket.this.custom_placement_config) == 0
    error_message = "A predefined dual-region should use its own code without custom placement."
  }
}

run "configurable_dual_region" {
  command = plan

  variables {
    location_type              = "dual-region"
    location                   = "US"
    dual_region_data_locations = ["us-east4", "us-west1"]
  }

  assert {
    condition = (
      google_storage_bucket.this.location == "US" &&
      toset(google_storage_bucket.this.custom_placement_config[0].data_locations) == toset(["US-EAST4", "US-WEST1"])
    )
    error_message = "A configurable dual-region should use the geography code and place data in both regions."
  }
}

run "rejects_location_for_a_regional_bucket" {
  command = plan

  variables {
    location = "US"
  }

  expect_failures = [var.location]
}

run "rejects_an_unknown_multi_region" {
  command = plan

  variables {
    location_type = "multi-region"
    location      = "NAM4"
  }

  expect_failures = [var.location]
}

run "rejects_an_unknown_predefined_dual_region" {
  command = plan

  variables {
    location_type = "dual-region"
    location      = "US"
  }

  expect_failures = [var.location]
}

run "rejects_one_dual_region_data_location" {
  command = plan

  variables {
    location_type              = "dual-region"
    location                   = "US"
    dual_region_data_locations = ["us-east4"]
  }

  expect_failures = [var.dual_region_data_locations]
}

run "rejects_dual_region_data_locations_outside_a_dual_region" {
  command = plan

  variables {
    location_type              = "multi-region"
    location                   = "US"
    dual_region_data_locations = ["us-east4", "us-west1"]
  }

  expect_failures = [var.dual_region_data_locations]
}

run "rejects_an_unknown_location_type" {
  command = plan

  variables {
    location_type = "zone"
  }

  expect_failures = [var.location_type]
}

################################################################################
# Name and project
################################################################################

run "accepts_a_long_dotted_name" {
  command = plan

  variables {
    name = "assets.${join("", [for i in range(60) : "a"])}.example.com"
  }

  assert {
    condition     = length(google_storage_bucket.this.name) > 63
    error_message = "A dotted name may be longer than 63 characters."
  }
}

run "rejects_uppercase_name" {
  command = plan

  variables {
    name = "Acme-Uploads"
  }

  expect_failures = [var.name]
}

run "rejects_name_ending_in_a_hyphen" {
  command = plan

  variables {
    name = "acme-uploads-"
  }

  expect_failures = [var.name]
}

run "rejects_short_name" {
  command = plan

  variables {
    name = "ab"
  }

  expect_failures = [var.name]
}

run "rejects_name_over_63_characters_without_dots" {
  command = plan

  variables {
    name = join("", [for i in range(64) : "a"])
  }

  expect_failures = [var.name]
}

run "rejects_dotted_part_over_63_characters" {
  command = plan

  variables {
    name = "${join("", [for i in range(64) : "a"])}.example.com"
  }

  expect_failures = [var.name]
}

run "rejects_consecutive_dots" {
  command = plan

  variables {
    name = "assets..example.com"
  }

  expect_failures = [var.name]
}

run "rejects_ip_address_name" {
  command = plan

  variables {
    name = "192.168.5.4"
  }

  expect_failures = [var.name]
}

run "rejects_goog_prefix" {
  command = plan

  variables {
    name = "googly-uploads"
  }

  expect_failures = [var.name]
}

run "rejects_google_misspelling" {
  command = plan

  variables {
    name = "acme-g00gle-uploads"
  }

  expect_failures = [var.name]
}

run "rejects_invalid_project_id" {
  command = plan

  variables {
    project_id = "Acme_Data"
  }

  expect_failures = [var.project_id]
}

run "rejects_invalid_region" {
  command = plan

  variables {
    region = "US-CENTRAL1"
  }

  expect_failures = [var.region]
}

################################################################################
# Storage class and Autoclass
################################################################################

run "autoclass_with_archive_terminal_class" {
  command = plan

  variables {
    autoclass_enabled                = true
    autoclass_terminal_storage_class = "ARCHIVE"
  }

  assert {
    condition     = google_storage_bucket.this.autoclass[0].enabled && google_storage_bucket.this.autoclass[0].terminal_storage_class == "ARCHIVE"
    error_message = "Autoclass should be on with the Archive terminal class."
  }
}

run "rejects_autoclass_with_a_colder_default_class" {
  command = plan

  variables {
    autoclass_enabled = true
    storage_class     = "NEARLINE"
  }

  expect_failures = [var.autoclass_enabled]
}

run "rejects_autoclass_with_set_storage_class_rule" {
  command = plan

  variables {
    autoclass_enabled = true
    lifecycle_rules   = [{ action = "SetStorageClass", storage_class = "COLDLINE", age = 90 }]
  }

  expect_failures = [var.autoclass_enabled]
}

run "rejects_autoclass_with_matches_storage_class_rule" {
  command = plan

  variables {
    autoclass_enabled = true
    lifecycle_rules   = [{ action = "Delete", age = 365, matches_storage_class = ["NEARLINE"] }]
  }

  expect_failures = [var.autoclass_enabled]
}

run "autoclass_allows_delete_rules" {
  command = plan

  variables {
    autoclass_enabled = true
    lifecycle_rules   = [{ action = "Delete", age = 365 }]
  }

  assert {
    condition     = google_storage_bucket.this.autoclass[0].enabled && length(google_storage_bucket.this.lifecycle_rule) == 1
    error_message = "Autoclass should allow a Delete rule that does not match storage classes."
  }
}

run "rejects_legacy_storage_class" {
  command = plan

  variables {
    storage_class = "REGIONAL"
  }

  expect_failures = [var.storage_class]
}

run "rejects_unknown_terminal_storage_class" {
  command = plan

  variables {
    autoclass_enabled                = true
    autoclass_terminal_storage_class = "COLDLINE"
  }

  expect_failures = [var.autoclass_terminal_storage_class]
}

################################################################################
# Lifecycle rules
################################################################################

run "lifecycle_rules" {
  command = plan

  variables {
    lifecycle_rules = [
      { action = "Delete", age = 30, matches_prefix = ["tmp/"], matches_suffix = [".log"], with_state = "LIVE" },
      { action = "SetStorageClass", storage_class = "COLDLINE", age = 90, matches_storage_class = ["STANDARD", "NEARLINE"] },
      { action = "Delete", days_since_noncurrent_time = 0, num_newer_versions = 3, with_state = "ARCHIVED" },
      { action = "Delete", days_since_custom_time = 0 },
      { action = "AbortIncompleteMultipartUpload", age = 0 },
    ]
  }

  assert {
    condition     = [for rule in google_storage_bucket.this.lifecycle_rule : one(rule.action).type] == ["Delete", "SetStorageClass", "Delete", "Delete", "AbortIncompleteMultipartUpload"]
    error_message = "Rules should keep their order and actions."
  }

  assert {
    condition = (
      one(google_storage_bucket.this.lifecycle_rule[0].condition).age == 30 &&
      one(google_storage_bucket.this.lifecycle_rule[0].condition).send_age_if_zero == false &&
      one(google_storage_bucket.this.lifecycle_rule[0].condition).matches_prefix == tolist(["tmp/"]) &&
      one(google_storage_bucket.this.lifecycle_rule[0].condition).matches_suffix == tolist([".log"]) &&
      one(google_storage_bucket.this.lifecycle_rule[0].condition).with_state == "LIVE"
    )
    error_message = "The first rule should delete live tmp/*.log objects after 30 days."
  }

  assert {
    condition = (
      one(google_storage_bucket.this.lifecycle_rule[1].action).storage_class == "COLDLINE" &&
      one(google_storage_bucket.this.lifecycle_rule[1].condition).matches_storage_class == tolist(["STANDARD", "NEARLINE"]) &&
      one(google_storage_bucket.this.lifecycle_rule[0].action).storage_class == null
    )
    error_message = "Only the SetStorageClass rule should name a target class."
  }

  assert {
    condition = (
      one(google_storage_bucket.this.lifecycle_rule[2].condition).days_since_noncurrent_time == 0 &&
      one(google_storage_bucket.this.lifecycle_rule[2].condition).send_days_since_noncurrent_time_if_zero &&
      one(google_storage_bucket.this.lifecycle_rule[2].condition).num_newer_versions == 3 &&
      one(google_storage_bucket.this.lifecycle_rule[2].condition).with_state == "ARCHIVED" &&
      one(google_storage_bucket.this.lifecycle_rule[2].condition).age == null
    )
    error_message = "A zero days_since_noncurrent_time should be sent, and a rule without age should not get one."
  }

  assert {
    condition = (
      one(google_storage_bucket.this.lifecycle_rule[3].condition).send_days_since_custom_time_if_zero &&
      one(google_storage_bucket.this.lifecycle_rule[3].condition).send_days_since_noncurrent_time_if_zero == false
    )
    error_message = "A zero days_since_custom_time should be sent, and only that flag set."
  }

  assert {
    condition     = one(google_storage_bucket.this.lifecycle_rule[4].condition).age == 0 && one(google_storage_bucket.this.lifecycle_rule[4].condition).send_age_if_zero
    error_message = "A zero age should be sent, so incomplete uploads are aborted at the first midnight."
  }
}

run "rejects_unknown_lifecycle_action" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Archive", age = 30 }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_set_storage_class_without_a_class" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "SetStorageClass", age = 30 }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_set_storage_class_to_standard" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "SetStorageClass", storage_class = "STANDARD", age = 30 }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_storage_class_on_a_delete_rule" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Delete", storage_class = "COLDLINE", age = 30 }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_a_rule_without_conditions" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Delete", with_state = "ANY" }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_abort_multipart_upload_with_other_conditions" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "AbortIncompleteMultipartUpload", age = 7, with_state = "LIVE" }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_fractional_age" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Delete", age = 1.5 }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_negative_days_since_custom_time" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Delete", days_since_custom_time = -1 }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_zero_newer_versions" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Delete", num_newer_versions = 0 }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_unknown_live_state" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Delete", age = 30, with_state = "NONCURRENT" }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_unknown_matched_storage_class" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Delete", age = 30, matches_storage_class = ["REGIONAL"] }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_empty_prefix" {
  command = plan

  variables {
    lifecycle_rules = [{ action = "Delete", age = 30, matches_prefix = [""] }]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_more_than_1000_prefixes_and_suffixes" {
  command = plan

  variables {
    lifecycle_rules = [
      { action = "Delete", age = 30, matches_prefix = [for i in range(600) : "p${i}/"] },
      { action = "Delete", age = 60, matches_suffix = [for i in range(401) : ".s${i}"] },
    ]
  }

  expect_failures = [var.lifecycle_rules]
}

run "rejects_more_than_100_rules" {
  command = plan

  variables {
    lifecycle_rules = [for i in range(101) : { action = "Delete", age = i }]
  }

  expect_failures = [var.lifecycle_rules]
}

################################################################################
# Access
################################################################################

run "access_grants" {
  command = plan

  variables {
    iam_members = {
      app-writer = { role = "roles/storage.objectUser", member = "serviceAccount:app@acme-data-123.iam.gserviceaccount.com" }
      readers    = { role = "roles/storage.objectViewer", member = "group:data-readers@example.com" }
    }
  }

  assert {
    condition     = toset(keys(google_storage_bucket_iam_member.this)) == toset(["app-writer", "readers"])
    error_message = "Grants should be addressed by their names, never by member, so an unknown member still plans."
  }

  assert {
    condition = (
      google_storage_bucket_iam_member.this["app-writer"].bucket == "acme-app-uploads" &&
      google_storage_bucket_iam_member.this["app-writer"].role == "roles/storage.objectUser" &&
      google_storage_bucket_iam_member.this["readers"].member == "group:data-readers@example.com"
    )
    error_message = "Each grant should add its member to its role on this bucket."
  }
}

run "public_grant_with_inherited_prevention" {
  command = plan

  variables {
    public_access_prevention = "inherited"
    iam_members = {
      public-read = { role = "roles/storage.objectViewer", member = "allUsers" }
    }
  }

  assert {
    condition     = google_storage_bucket.this.public_access_prevention == "inherited" && google_storage_bucket_iam_member.this["public-read"].member == "allUsers"
    error_message = "allUsers should be granted once public access prevention is inherited."
  }
}

run "rejects_all_users_while_prevention_is_enforced" {
  command = plan

  variables {
    iam_members = {
      public-read = { role = "roles/storage.objectViewer", member = "allUsers" }
    }
  }

  expect_failures = [var.iam_members]
}

run "rejects_all_authenticated_users_while_prevention_is_enforced" {
  command = plan

  variables {
    iam_members = {
      signed-in = { role = "roles/storage.objectViewer", member = "allAuthenticatedUsers" }
    }
  }

  expect_failures = [var.iam_members]
}

run "rejects_the_same_grant_twice" {
  command = plan

  variables {
    iam_members = {
      app        = { role = "roles/storage.objectViewer", member = "serviceAccount:app@acme-data-123.iam.gserviceaccount.com" }
      app-reader = { role = "roles/storage.objectViewer", member = "serviceAccount:app@acme-data-123.iam.gserviceaccount.com" }
    }
  }

  expect_failures = [var.iam_members]
}

# The provider compares most members without letter case, so these are one binding.
run "rejects_the_same_grant_in_another_letter_case" {
  command = plan

  variables {
    iam_members = {
      alice       = { role = "roles/storage.objectViewer", member = "user:Alice@example.com" }
      alice-lower = { role = "roles/storage.objectViewer", member = "user:alice@example.com" }
    }
  }

  expect_failures = [var.iam_members]
}

# principalSet: members are case-sensitive, so these are two bindings.
run "principal_sets_differing_in_letter_case_are_two_grants" {
  command = plan

  variables {
    iam_members = {
      ci-upper = { role = "roles/storage.objectViewer", member = "principalSet://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/ci/attribute.repository/Acme/App" }
      ci-lower = { role = "roles/storage.objectViewer", member = "principalSet://iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/ci/attribute.repository/acme/app" }
    }
  }

  assert {
    condition     = length(google_storage_bucket_iam_member.this) == 2
    error_message = "principalSet members that differ in letter case should be two grants."
  }
}

run "rejects_member_without_a_type" {
  command = plan

  variables {
    iam_members = {
      app = { role = "roles/storage.objectViewer", member = "app@acme-data-123.iam.gserviceaccount.com" }
    }
  }

  expect_failures = [var.iam_members]
}

run "rejects_role_without_roles_prefix" {
  command = plan

  variables {
    iam_members = {
      app = { role = "storage.objectViewer", member = "serviceAccount:app@acme-data-123.iam.gserviceaccount.com" }
    }
  }

  expect_failures = [var.iam_members]
}

run "rejects_invalid_grant_name" {
  command = plan

  variables {
    iam_members = {
      "App Writer" = { role = "roles/storage.objectViewer", member = "serviceAccount:app@acme-data-123.iam.gserviceaccount.com" }
    }
  }

  expect_failures = [var.iam_members]
}

run "rejects_unknown_public_access_prevention" {
  command = plan

  variables {
    public_access_prevention = "unspecified"
  }

  expect_failures = [var.public_access_prevention]
}

################################################################################
# Data protection
################################################################################

run "soft_delete_off_and_versioning_off" {
  command = plan

  variables {
    soft_delete_retention_days = 0
    versioning_enabled         = false
  }

  assert {
    condition     = google_storage_bucket.this.soft_delete_policy[0].retention_duration_seconds == 0 && google_storage_bucket.this.versioning[0].enabled == false
    error_message = "Soft delete should be sent as 0 to turn it off, and versioning off."
  }
}

run "rejects_soft_delete_under_7_days" {
  command = plan

  variables {
    soft_delete_retention_days = 3
  }

  expect_failures = [var.soft_delete_retention_days]
}

run "rejects_soft_delete_over_90_days" {
  command = plan

  variables {
    soft_delete_retention_days = 91
  }

  expect_failures = [var.soft_delete_retention_days]
}

run "unlocked_retention_policy" {
  command = plan

  variables {
    retention_period_days = 30
  }

  assert {
    condition = (
      google_storage_bucket.this.retention_policy[0].retention_period == "2592000" &&
      google_storage_bucket.this.retention_policy[0].is_locked == false &&
      google_storage_bucket.this.deletion_policy == "DELETE" &&
      google_storage_bucket.this.versioning[0].enabled
    )
    error_message = "A 30-day policy should be unlocked, keep versioning, and leave the bucket deletable."
  }
}

run "locked_retention_policy_prevents_deletion" {
  command = plan

  variables {
    retention_period_days         = 36500
    retention_policy_lock_enabled = true
  }

  assert {
    condition = (
      google_storage_bucket.this.retention_policy[0].retention_period == "3153600000" &&
      google_storage_bucket.this.retention_policy[0].is_locked &&
      google_storage_bucket.this.deletion_policy == "PREVENT"
    )
    error_message = "A locked policy should be locked, and Terraform should refuse to delete the bucket."
  }
}

run "rejects_lock_without_retention_period" {
  command = plan

  variables {
    retention_policy_lock_enabled = true
  }

  expect_failures = [var.retention_policy_lock_enabled]
}

run "rejects_retention_over_100_years" {
  command = plan

  variables {
    retention_period_days = 36501
  }

  expect_failures = [var.retention_period_days]
}

run "rejects_zero_retention_period" {
  command = plan

  variables {
    retention_period_days = 0
  }

  expect_failures = [var.retention_period_days]
}

################################################################################
# CORS, encryption, access logs, requester pays, force destroy
################################################################################

run "everything_optional_on" {
  command = plan

  variables {
    location_type            = "multi-region"
    location                 = "US"
    kms_key_name             = "projects/acme-security-1/locations/us/keyRings/storage/cryptoKeys/uploads"
    access_log_bucket        = "acme-access-logs"
    access_log_object_prefix = "uploads"
    requester_pays_enabled   = true
    force_destroy_enabled    = true
    labels                   = { "Team:Owner" = "Data Platform" }
    cors_rules = [
      { origins = ["https://app.example.com"], methods = ["GET", "PUT"], response_headers = ["Content-Type"], max_age_seconds = 3600 },
    ]
  }

  assert {
    condition     = google_storage_bucket.this.encryption[0].default_kms_key_name == "projects/acme-security-1/locations/us/keyRings/storage/cryptoKeys/uploads"
    error_message = "The CMEK key should encrypt new objects by default."
  }

  assert {
    condition     = google_storage_bucket.this.logging[0].log_bucket == "acme-access-logs" && google_storage_bucket.this.logging[0].log_object_prefix == "uploads"
    error_message = "Access logs should go to the log bucket under the prefix."
  }

  assert {
    condition = (
      google_storage_bucket.this.cors[0].origin == tolist(["https://app.example.com"]) &&
      google_storage_bucket.this.cors[0].method == tolist(["GET", "PUT"]) &&
      google_storage_bucket.this.cors[0].response_header == tolist(["Content-Type"]) &&
      google_storage_bucket.this.cors[0].max_age_seconds == 3600
    )
    error_message = "The CORS rule should be passed through."
  }

  assert {
    condition     = google_storage_bucket.this.requester_pays && google_storage_bucket.this.force_destroy
    error_message = "Requester pays and force destroy should be on."
  }

  assert {
    condition     = local.labels["team-owner"] == "data-platform"
    error_message = "Labels should be rewritten into label syntax."
  }
}

run "kms_key_in_a_configurable_dual_regions_geography" {
  command = plan

  variables {
    location_type              = "dual-region"
    location                   = "US"
    dual_region_data_locations = ["us-east4", "us-west1"]
    kms_key_name               = "projects/acme-security-1/locations/us/keyRings/storage/cryptoKeys/uploads"
  }

  assert {
    condition     = google_storage_bucket.this.encryption[0].default_kms_key_name == "projects/acme-security-1/locations/us/keyRings/storage/cryptoKeys/uploads"
    error_message = "A configurable dual-region should take a key in its geography."
  }
}

# Cloud KMS calls the EU multi-region europe; it has no eu location.
run "eu_multi_region_takes_a_europe_kms_key" {
  command = plan

  variables {
    location_type = "multi-region"
    location      = "EU"
    kms_key_name  = "projects/acme-security-1/locations/europe/keyRings/storage/cryptoKeys/uploads"
  }

  assert {
    condition     = google_storage_bucket.this.encryption[0].default_kms_key_name == "projects/acme-security-1/locations/europe/keyRings/storage/cryptoKeys/uploads"
    error_message = "An EU multi-region bucket should take a key in europe."
  }
}

run "rejects_eu_kms_key_for_eu_multi_region" {
  command = plan

  variables {
    location_type = "multi-region"
    location      = "EU"
    kms_key_name  = "projects/acme-security-1/locations/eu/keyRings/storage/cryptoKeys/uploads"
  }

  expect_failures = [google_storage_bucket.this]
}

run "eu_configurable_dual_region_takes_a_europe_kms_key" {
  command = plan

  variables {
    location_type              = "dual-region"
    location                   = "EU"
    dual_region_data_locations = ["europe-west1", "europe-west4"]
    kms_key_name               = "projects/acme-security-1/locations/europe/keyRings/storage/cryptoKeys/uploads"
  }

  assert {
    condition     = google_storage_bucket.this.encryption[0].default_kms_key_name == "projects/acme-security-1/locations/europe/keyRings/storage/cryptoKeys/uploads"
    error_message = "An EU configurable dual-region bucket should take a key in europe."
  }
}

run "rejects_eu_kms_key_for_eu_configurable_dual_region" {
  command = plan

  variables {
    location_type              = "dual-region"
    location                   = "EU"
    dual_region_data_locations = ["europe-west1", "europe-west4"]
    kms_key_name               = "projects/acme-security-1/locations/eu/keyRings/storage/cryptoKeys/uploads"
  }

  expect_failures = [google_storage_bucket.this]
}

run "rejects_kms_key_in_another_location" {
  command = plan

  variables {
    kms_key_name = "projects/acme-security-1/locations/us/keyRings/storage/cryptoKeys/uploads"
  }

  expect_failures = [google_storage_bucket.this]
}

run "rejects_kms_key_version" {
  command = plan

  variables {
    kms_key_name = "projects/acme-security-1/locations/us-central1/keyRings/storage/cryptoKeys/uploads/cryptoKeyVersions/1"
  }

  expect_failures = [var.kms_key_name]
}

run "rejects_cors_rule_without_origins" {
  command = plan

  variables {
    cors_rules = [{ origins = [], methods = ["GET"] }]
  }

  expect_failures = [var.cors_rules]
}

run "rejects_unknown_cors_method" {
  command = plan

  variables {
    cors_rules = [{ origins = ["*"], methods = ["FETCH"] }]
  }

  expect_failures = [var.cors_rules]
}

run "rejects_negative_cors_max_age" {
  command = plan

  variables {
    cors_rules = [{ origins = ["*"], methods = ["GET"], max_age_seconds = -1 }]
  }

  expect_failures = [var.cors_rules]
}

run "rejects_access_log_bucket_url" {
  command = plan

  variables {
    access_log_bucket = "gs://acme-access-logs"
  }

  expect_failures = [var.access_log_bucket]
}
