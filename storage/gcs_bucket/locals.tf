locals {
  ################################################################################
  # Labels
  ################################################################################

  # GCP label keys and values allow only lowercase letters, numbers, hyphens,
  # and underscores, up to 63 characters.
  default_labels = {
    managed-by = "terraform"
    module     = "storage-gcs-bucket"
  }
  labels = {
    for key, value in merge(local.default_labels, var.labels) :
    substr(replace(lower(key), "/[^a-z0-9_-]/", "-"), 0, 63) => substr(replace(lower(value), "/[^a-z0-9_-]/", "-"), 0, 63)
  }

  ################################################################################
  # Location
  ################################################################################

  # A configurable dual-region is its geography's code (US) plus a placement
  # of two regions; every other location is one code.
  location           = var.location_type == "region" ? upper(var.region) : upper(var.location)
  dual_region_places = [for region in var.dual_region_data_locations : upper(region)]

  # A CMEK key must be in the Cloud KMS location matching the bucket's
  # location code: the region, the multi-region, the predefined dual-region,
  # or a configurable dual-region's geography. KMS names every code the same
  # in lowercase except EU, which it calls europe.
  kms_key_location          = var.kms_key_name == null ? null : split("/", var.kms_key_name)[3]
  kms_key_required_location = lookup({ EU = "europe" }, local.location, lower(local.location))
}
