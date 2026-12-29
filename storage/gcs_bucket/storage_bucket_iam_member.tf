################################################################################
# Bucket IAM
################################################################################

# Additive grants: each adds one member to one role and leaves every other
# binding on the bucket alone. Keyed by the caller's names, never by member,
# so a member known only after apply still plans.
resource "google_storage_bucket_iam_member" "this" {
  for_each = var.iam_members

  bucket = google_storage_bucket.this.name
  role   = each.value.role
  member = each.value.member
}
