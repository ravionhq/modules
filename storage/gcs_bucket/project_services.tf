################################################################################
# Project services
################################################################################

# disable_on_destroy is false because other modules and workloads in the
# project use the same API.
resource "google_project_service" "storage" {
  service            = "storage.googleapis.com"
  disable_on_destroy = false
}
