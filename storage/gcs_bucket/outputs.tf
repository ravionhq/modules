output "name" {
  description = "Name of the bucket."
  value       = google_storage_bucket.this.name
}

output "url" {
  description = "URL of the bucket, gs://<name>."
  value       = google_storage_bucket.this.url
}

output "self_link" {
  description = "Self link of the bucket."
  value       = google_storage_bucket.this.self_link
}

output "location" {
  description = "Location code of the bucket, such as US-CENTRAL1, NAM4, or US."
  value       = google_storage_bucket.this.location
}

output "project_id" {
  description = "ID of the project that owns the bucket."
  value       = var.project_id
}
