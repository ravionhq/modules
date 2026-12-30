################################################################################
# General
################################################################################

variable "project_id" {
  type        = string
  description = "ID of the Google Cloud project to create the bucket in."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "The project_id must be a valid Google Cloud project ID (6-30 characters, lowercase letters, numbers, and hyphens, starting with a letter)."
  }
}

variable "region" {
  type        = string
  description = "Google Cloud region of the provider, and of the bucket when location_type is region."

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "The region must be a Google Cloud region name, such as us-central1."
  }
}

variable "labels" {
  type        = map(string)
  description = "Labels to assign to the bucket. Keys and values are lowercased and invalid characters are replaced with hyphens."
  default     = {}
}

################################################################################
# Bucket
################################################################################

variable "name" {
  type        = string
  description = "Name of the bucket. Bucket names are global across every Google Cloud project and publicly visible, so keep anything private out of them. A name with dots must be a domain whose ownership you have verified."

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9._-]*[a-z0-9]$", var.name))
    error_message = "The bucket name must contain only lowercase letters, numbers, hyphens, underscores, and dots, and start and end with a letter or number."
  }

  validation {
    condition = length(var.name) >= 3 && (
      strcontains(var.name, ".")
      ? length(var.name) <= 222 && alltrue([for part in split(".", var.name) : length(part) >= 1 && length(part) <= 63])
      : length(var.name) <= 63
    )
    error_message = "The bucket name must be 3-63 characters, or up to 222 characters with dots where each dot-separated part is 1-63 characters."
  }

  validation {
    condition     = !can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}$", var.name))
    error_message = "The bucket name must not be an IP address in dotted-decimal notation."
  }

  validation {
    condition     = !startswith(var.name, "goog") && !can(regex("g[o0][o0]g[l1][e3]", var.name))
    error_message = "The bucket name must not start with goog or contain google or a close misspelling of it."
  }
}

variable "location_type" {
  type        = string
  description = "Where the bucket stores data: region (the region variable), dual-region (a pair of regions), or multi-region (a large geographic area). Cannot be changed after creation."
  default     = "region"

  validation {
    condition     = contains(["region", "dual-region", "multi-region"], var.location_type)
    error_message = "The location_type must be region, dual-region, or multi-region."
  }
}

variable "location" {
  type        = string
  description = <<-EOT
    Location code for a dual-region or multi-region bucket; null for a
    regional bucket. A multi-region is US, EU, or ASIA. A predefined
    dual-region is ASIA1, EUR4, EUR5, EUR7, EUR8, or NAM4. A configurable
    dual-region is the code of its geography (ASIA, AU, CA, DE, EU, IN, IT,
    or US) with its two regions in dual_region_data_locations.
  EOT
  default     = null

  validation {
    condition = (
      var.location_type == "region" ? var.location == null :
      var.location_type == "multi-region" ? contains(["US", "EU", "ASIA"], upper(coalesce(var.location, "-"))) :
      length(var.dual_region_data_locations) == 0
      ? contains(["ASIA1", "EUR4", "EUR5", "EUR7", "EUR8", "NAM4"], upper(coalesce(var.location, "-")))
      : contains(["ASIA", "AU", "CA", "DE", "EU", "IN", "IT", "US"], upper(coalesce(var.location, "-")))
    )
    error_message = "Leave location null for a regional bucket. A multi-region bucket needs US, EU, or ASIA. A predefined dual-region needs ASIA1, EUR4, EUR5, EUR7, EUR8, or NAM4. A configurable dual-region needs ASIA, AU, CA, DE, EU, IN, IT, or US with two dual_region_data_locations."
  }
}

variable "dual_region_data_locations" {
  type        = list(string)
  description = "The two regions of a configurable dual-region, such as [\"us-east4\", \"us-west1\"]. Both must belong to the geography in location. Empty for every other location."
  default     = []

  validation {
    condition = (
      length(var.dual_region_data_locations) == 0 ||
      var.location_type == "dual-region" &&
      length(distinct([for region in var.dual_region_data_locations : lower(region)])) == 2 &&
      length(var.dual_region_data_locations) == 2 &&
      alltrue([for region in var.dual_region_data_locations : can(regex("^[a-z]+-[a-z]+[0-9]+$", lower(region)))])
    )
    error_message = "The dual_region_data_locations must be empty, or two different region names, such as us-east4 and us-west1, for a dual-region bucket."
  }
}

variable "storage_class" {
  type        = string
  description = "Default storage class of new objects: STANDARD, NEARLINE, COLDLINE, or ARCHIVE. Must be STANDARD with Autoclass."
  default     = "STANDARD"

  validation {
    condition     = contains(["STANDARD", "NEARLINE", "COLDLINE", "ARCHIVE"], var.storage_class)
    error_message = "The storage_class must be STANDARD, NEARLINE, COLDLINE, or ARCHIVE."
  }
}

variable "autoclass_enabled" {
  type        = bool
  description = "Let Cloud Storage move each object between storage classes by how often it is read. Google refuses Autoclass with a default storage class other than STANDARD and with lifecycle rules that change or match storage classes."
  default     = false

  validation {
    condition     = !var.autoclass_enabled || var.storage_class == "STANDARD"
    error_message = "Autoclass needs storage_class STANDARD; Cloud Storage refuses any other default storage class on an Autoclass bucket."
  }

  validation {
    condition     = !var.autoclass_enabled || alltrue([for rule in var.lifecycle_rules : rule.action != "SetStorageClass" && length(rule.matches_storage_class) == 0])
    error_message = "Autoclass cannot be combined with lifecycle rules that use the SetStorageClass action or the matches_storage_class condition; Autoclass manages storage classes itself."
  }
}

variable "autoclass_terminal_storage_class" {
  type        = string
  description = "Coldest class Autoclass moves objects that are not read to: NEARLINE, or ARCHIVE to go on through COLDLINE to ARCHIVE."
  default     = "NEARLINE"

  validation {
    condition     = contains(["NEARLINE", "ARCHIVE"], var.autoclass_terminal_storage_class)
    error_message = "The autoclass_terminal_storage_class must be NEARLINE or ARCHIVE."
  }
}

variable "requester_pays_enabled" {
  type        = bool
  description = "Bill requests and data transfer to the requester's project instead of this one. Requests must then name a project to bill."
  default     = false
}

variable "force_destroy_enabled" {
  type        = bool
  description = "Delete every object in the bucket when the bucket is destroyed. Without it, destroying a bucket that still holds objects fails."
  default     = false
}

################################################################################
# Access
################################################################################

variable "public_access_prevention" {
  type        = string
  description = "enforced blocks every grant to allUsers and allAuthenticatedUsers. inherited allows them unless the organization policy storage.publicAccessPrevention enforces prevention."
  default     = "enforced"

  validation {
    condition     = contains(["enforced", "inherited"], var.public_access_prevention)
    error_message = "The public_access_prevention must be enforced or inherited."
  }
}

variable "iam_members" {
  type = map(object({
    role   = string
    member = string
  }))
  description = <<-EOT
    IAM roles granted on the bucket, keyed by a short name for each grant, such
    as { app-writer = { role = "roles/storage.objectUser", member =
    "serviceAccount:app@my-project.iam.gserviceaccount.com" } }. Each grant is
    added alongside the bucket's other grants, so grants other modules make on
    the bucket stay. The key, not the member, identifies a grant, so a member
    known only after apply plans normally. Renaming a key removes and adds the
    same binding in one apply, which can leave it missing until the next apply.
  EOT
  default     = {}

  validation {
    condition     = alltrue([for key in keys(var.iam_members) : can(regex("^[a-z0-9]([a-z0-9_-]{0,62}[a-z0-9])?$", key))])
    error_message = "Each iam_members key must be 1-64 lowercase letters, numbers, hyphens, or underscores, starting and ending with a letter or number."
  }

  validation {
    condition     = alltrue([for grant in values(var.iam_members) : can(regex("^(roles/[A-Za-z0-9_.]+|projects/[a-z][a-z0-9-]{4,28}[a-z0-9]/roles/[A-Za-z0-9_.]+|organizations/[0-9]+/roles/[A-Za-z0-9_.]+)$", grant.role))])
    error_message = "Each iam_members role must be a predefined role (roles/...) or a custom role (projects/<project>/roles/... or organizations/<id>/roles/...)."
  }

  validation {
    condition     = alltrue([for grant in values(var.iam_members) : can(regex("^((user|serviceAccount|group|domain|principal|principalSet|projectOwner|projectEditor|projectViewer|deleted:user|deleted:serviceAccount|deleted:group):.+|allUsers|allAuthenticatedUsers)$", grant.member))])
    error_message = "Each iam_members member must be an IAM principal such as user:name@example.com, serviceAccount:name@project.iam.gserviceaccount.com, group:team@example.com, domain:example.com, allUsers, or allAuthenticatedUsers."
  }

  # Two grants of one pair would share a binding, and removing either would
  # remove it. Like the provider's NormalizeIamPrincipalCasing, compare a
  # member's value after its type without letter case, unless the provider's
  # IamPrincipalIsCaseSensitive holds: allUsers, allAuthenticatedUsers,
  # principal:, principalSet:, and principalHierarchy:.
  validation {
    condition = length(distinct([
      for grant in values(var.iam_members) : [
        grant.role,
        (
          strcontains(grant.member, "allUsers") || strcontains(grant.member, "allAuthenticatedUsers") ||
          can(regex("^(?:(?:deleted|iamMember):)?(?:principal|principalSet|principalHierarchy):", grant.member))
          ? grant.member
          : try("${regex("^(?:(?:deleted|iamMember):[^:]*:|[^:]*:)", grant.member)}${lower(trimprefix(grant.member, regex("^(?:(?:deleted|iamMember):[^:]*:|[^:]*:)", grant.member)))}", grant.member)
        )
      ]
    ])) == length(var.iam_members)
    error_message = "Each role and member pair can only be granted once in iam_members. Members are compared without letter case, except allUsers, allAuthenticatedUsers, and principal:, principalSet:, and principalHierarchy: members."
  }

  validation {
    condition     = var.public_access_prevention != "enforced" || alltrue([for grant in values(var.iam_members) : !contains(["allUsers", "allAuthenticatedUsers"], grant.member)])
    error_message = "allUsers and allAuthenticatedUsers cannot be granted while public_access_prevention is enforced. Set it to inherited to make the bucket public."
  }
}

################################################################################
# Data protection
################################################################################

variable "versioning_enabled" {
  type        = bool
  description = "Keep a replaced or deleted object as a noncurrent version. Noncurrent versions are billed like live objects until a lifecycle rule deletes them."
  default     = true
}

variable "soft_delete_retention_days" {
  type        = number
  description = "Days a deleted object stays restorable, from 7 to 90, or 0 to turn soft delete off. Soft-deleted objects are billed as stored until the period ends."
  default     = 7

  validation {
    condition     = floor(var.soft_delete_retention_days) == var.soft_delete_retention_days && (var.soft_delete_retention_days == 0 || var.soft_delete_retention_days >= 7 && var.soft_delete_retention_days <= 90)
    error_message = "The soft_delete_retention_days must be 0 or a whole number of days from 7 to 90."
  }
}

variable "retention_period_days" {
  type        = number
  description = "Days every object must be kept before it can be deleted or replaced, up to 36500 (about 100 years). Null sets no retention policy."
  default     = null

  validation {
    condition     = var.retention_period_days == null || try(floor(var.retention_period_days) == var.retention_period_days && var.retention_period_days >= 1 && var.retention_period_days <= 36500, false)
    error_message = "The retention_period_days must be a whole number of days from 1 to 36500, or null."
  }
}

variable "retention_policy_lock_enabled" {
  type        = bool
  description = "Lock the retention policy. Locking is permanent: the policy can never be removed or shortened, the bucket cannot be deleted until every object has met it, and Google places a lien that blocks deleting the project. While locked, this module refuses to delete the bucket."
  default     = false

  validation {
    condition     = !var.retention_policy_lock_enabled || var.retention_period_days != null
    error_message = "Locking needs a retention policy: set retention_period_days."
  }
}

################################################################################
# Lifecycle rules
################################################################################

variable "lifecycle_rules" {
  type = list(object({
    action                     = string
    storage_class              = optional(string)
    age                        = optional(number)
    days_since_noncurrent_time = optional(number)
    days_since_custom_time     = optional(number)
    num_newer_versions         = optional(number)
    with_state                 = optional(string)
    matches_prefix             = optional(list(string), [])
    matches_suffix             = optional(list(string), [])
    matches_storage_class      = optional(list(string), [])
  }))
  description = <<-EOT
    Object Lifecycle Management rules. action is Delete, SetStorageClass (with
    storage_class NEARLINE, COLDLINE, or ARCHIVE), or
    AbortIncompleteMultipartUpload. An object must match every condition a rule
    sets: age (days since creation), days_since_noncurrent_time,
    days_since_custom_time (days since the object's Custom-Time),
    num_newer_versions, with_state (LIVE, ARCHIVED for noncurrent versions, or
    ANY), matches_prefix, matches_suffix, and matches_storage_class.
    AbortIncompleteMultipartUpload takes only age, matches_prefix, and
    matches_suffix.
  EOT
  default     = []

  validation {
    condition     = length(var.lifecycle_rules) <= 100
    error_message = "A bucket can have at most 100 lifecycle rules here."
  }

  validation {
    condition     = alltrue([for rule in var.lifecycle_rules : contains(["Delete", "SetStorageClass", "AbortIncompleteMultipartUpload"], rule.action)])
    error_message = "Each lifecycle rule action must be Delete, SetStorageClass, or AbortIncompleteMultipartUpload."
  }

  validation {
    condition = alltrue([
      for rule in var.lifecycle_rules :
      rule.action == "SetStorageClass" ? contains(["NEARLINE", "COLDLINE", "ARCHIVE"], coalesce(rule.storage_class, "-")) : rule.storage_class == null
    ])
    error_message = "A SetStorageClass rule needs storage_class NEARLINE, COLDLINE, or ARCHIVE, the classes Cloud Storage moves objects to; other actions take no storage_class."
  }

  validation {
    condition = alltrue([
      for rule in var.lifecycle_rules :
      rule.age != null || rule.days_since_noncurrent_time != null || rule.days_since_custom_time != null || rule.num_newer_versions != null ||
      contains(["LIVE", "ARCHIVED"], coalesce(rule.with_state, "ANY")) || length(rule.matches_prefix) + length(rule.matches_suffix) + length(rule.matches_storage_class) > 0
    ])
    error_message = "Each lifecycle rule needs at least one condition. with_state ANY on its own matches nothing in particular, so it does not count."
  }

  validation {
    condition = alltrue([
      for rule in var.lifecycle_rules :
      rule.action != "AbortIncompleteMultipartUpload" || (
        rule.days_since_noncurrent_time == null && rule.days_since_custom_time == null && rule.num_newer_versions == null &&
        rule.with_state == null && length(rule.matches_storage_class) == 0
      )
    ])
    error_message = "An AbortIncompleteMultipartUpload rule can only use age, matches_prefix, and matches_suffix; Cloud Storage refuses its other conditions."
  }

  validation {
    condition = alltrue(flatten([
      for rule in var.lifecycle_rules : [
        for days in [rule.age, rule.days_since_noncurrent_time, rule.days_since_custom_time] :
        days == null ? true : floor(days) == days && days >= 0
      ]
    ]))
    error_message = "Lifecycle rule age, days_since_noncurrent_time, and days_since_custom_time must be whole numbers of days, 0 or more."
  }

  validation {
    condition     = alltrue([for rule in var.lifecycle_rules : rule.num_newer_versions == null ? true : floor(rule.num_newer_versions) == rule.num_newer_versions && rule.num_newer_versions >= 1])
    error_message = "Lifecycle rule num_newer_versions must be a whole number, 1 or more."
  }

  validation {
    condition     = alltrue([for rule in var.lifecycle_rules : rule.with_state == null || contains(["LIVE", "ARCHIVED", "ANY"], coalesce(rule.with_state, "-"))])
    error_message = "Lifecycle rule with_state must be LIVE, ARCHIVED, or ANY."
  }

  validation {
    condition     = alltrue(flatten([for rule in var.lifecycle_rules : [for class in rule.matches_storage_class : contains(["STANDARD", "NEARLINE", "COLDLINE", "ARCHIVE"], class)]]))
    error_message = "Lifecycle rule matches_storage_class values must be STANDARD, NEARLINE, COLDLINE, or ARCHIVE."
  }

  validation {
    condition = (
      sum(concat([0], [for rule in var.lifecycle_rules : length(rule.matches_prefix) + length(rule.matches_suffix)])) <= 1000 &&
      alltrue(flatten([for rule in var.lifecycle_rules : [for text in concat(rule.matches_prefix, rule.matches_suffix) : length(text) >= 1 && length(text) <= 1024]]))
    )
    error_message = "Lifecycle rules can have at most 1000 prefixes and suffixes in total, each 1-1024 characters."
  }
}

################################################################################
# CORS
################################################################################

variable "cors_rules" {
  type = list(object({
    origins          = list(string)
    methods          = list(string)
    response_headers = optional(list(string), [])
    max_age_seconds  = optional(number)
  }))
  description = "Cross-origin resource sharing rules for browsers that read or write objects from other origins. origins and methods accept \"*\" for any. response_headers lists the headers browsers may expose; max_age_seconds is how long a browser caches a preflight answer."
  default     = []

  validation {
    condition     = alltrue([for rule in var.cors_rules : length(rule.origins) > 0 && length(rule.methods) > 0])
    error_message = "Each CORS rule needs at least one origin and one method."
  }

  validation {
    condition     = alltrue(flatten([for rule in var.cors_rules : [for method in rule.methods : contains(["GET", "HEAD", "PUT", "POST", "DELETE", "PATCH", "OPTIONS", "*"], method)]]))
    error_message = "CORS methods must be GET, HEAD, PUT, POST, DELETE, PATCH, OPTIONS, or *."
  }

  validation {
    condition     = alltrue([for rule in var.cors_rules : rule.max_age_seconds == null ? true : floor(rule.max_age_seconds) == rule.max_age_seconds && rule.max_age_seconds >= 0])
    error_message = "CORS max_age_seconds must be a whole number, 0 or more."
  }
}

################################################################################
# Encryption
################################################################################

variable "kms_key_name" {
  type        = string
  description = "Cloud KMS key that encrypts new objects by default, as projects/<project>/locations/<location>/keyRings/<ring>/cryptoKeys/<key>. Null uses Google-managed encryption. The key must be in the Cloud KMS location of the bucket's location code, which is europe for EU, and the project's Cloud Storage service agent must hold roles/cloudkms.cryptoKeyEncrypterDecrypter on it before apply; this module does not grant it."
  default     = null

  validation {
    condition     = var.kms_key_name == null || can(regex("^projects/[^/]+/locations/[a-z0-9-]+/keyRings/[A-Za-z0-9_-]{1,63}/cryptoKeys/[A-Za-z0-9_-]{1,63}$", var.kms_key_name))
    error_message = "The kms_key_name must be a Cloud KMS key ID: projects/<project>/locations/<location>/keyRings/<ring>/cryptoKeys/<key>, without a key version."
  }
}

################################################################################
# Access logs
################################################################################

variable "access_log_bucket" {
  type        = string
  description = "Bucket that receives this bucket's hourly usage and daily storage logs, by name. The group cloud-storage-analytics@google.com needs roles/storage.objectCreator on it. Null writes no access logs."
  default     = null

  validation {
    condition     = var.access_log_bucket == null || can(regex("^[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]$", var.access_log_bucket))
    error_message = "The access_log_bucket must be a Cloud Storage bucket name, without gs://."
  }
}

variable "access_log_object_prefix" {
  type        = string
  description = "Prefix of the log objects written to access_log_bucket. Null uses the bucket's name."
  default     = null
}
