################################################################################
# Cluster access
#
# Azure RBAC authorizes Kubernetes API requests with role assignments scoped to
# this cluster, so each grant belongs to this stack alone and is removed with
# it without touching other clusters.
#
# Members also get the Cluster User role, which lets them download a
# kubeconfig (it holds no credentials; kubelogin signs them in).
################################################################################

resource "azurerm_role_assignment" "runner_cluster_admin" {
  count = var.runner_cluster_admin_enabled ? 1 : 0

  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "access" {
  for_each = var.access_members

  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = each.value.role
  principal_id         = each.value.principal_id
}

resource "azurerm_role_assignment" "access_cluster_user" {
  for_each = var.access_members

  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = each.value.principal_id
}

################################################################################
# Image pulls
#
# Nodes pull with the kubelet identity AKS creates in the node resource group.
################################################################################

resource "azurerm_role_assignment" "kubelet_acr_pull" {
  for_each = toset(var.acr_ids)

  scope                = each.value
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.this.kubelet_identity[0].object_id
  principal_type       = "ServicePrincipal"
}
