# The Compute data sources wait for the project's APIs, so the first apply on a
# project with the Compute Engine API off enables it before reading.
data "google_compute_zones" "available" {
  region = var.region
  status = "UP"

  depends_on = [google_project_service.this]
}

# Looked up so a missing network or subnetwork fails the apply, not a build.
data "google_compute_network" "this" {
  count = var.subnetwork == null ? 1 : 0

  name    = var.network
  project = local.network_project_id

  depends_on = [google_project_service.this]
}

data "google_compute_subnetwork" "this" {
  count = var.subnetwork == null ? 0 : 1

  name    = var.subnetwork
  region  = var.region
  project = local.network_project_id

  depends_on = [google_project_service.this]
}
