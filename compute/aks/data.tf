################################################################################
# Data Sources
################################################################################

# Tenant for Microsoft Entra ID integration, and the object ID of the identity
# running Terraform, which is granted cluster admin when
# runner_cluster_admin_enabled is true.
data "azurerm_client_config" "current" {}
