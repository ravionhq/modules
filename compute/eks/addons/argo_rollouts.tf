################################################################################
# Argo Rollouts (Helm)
#
# Installs the Argo Rollouts progressive-delivery controller with the
# Gateway API traffic router plugin (`argoproj-labs/gatewayAPI`) pre-mounted
# from an init container so pods do not download binaries over the internet at
# runtime. Enables blue/green, canary, and linear traffic shifting on EKS web
# services via Kubernetes Gateway API HTTPRoutes.
################################################################################

resource "helm_release" "argo_rollouts" {
  count = var.argo_rollouts_enabled ? 1 : 0

  name       = "argo-rollouts"
  namespace  = var.argo_rollouts_namespace
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-rollouts"
  version    = var.argo_rollouts_chart_version

  create_namespace = true
  upgrade_install  = true
  wait             = true

  values = concat(
    [yamlencode({
      installCRDs = true
      controller = merge(
        {
          affinity = local.addon_affinity
          initContainers = [{
            name    = "copy-gwapi-plugin"
            image   = var.argo_rollouts_gateway_api_plugin_image
            command = ["/bin/sh", "-c"]
            args    = ["cp /bin/rollouts-plugin-trafficrouter-gatewayapi /plugins/gatewayapi-plugin"]
            volumeMounts = [{
              name      = "gwapi-plugin-vol"
              mountPath = "/plugins"
            }]
          }]
          volumeMounts = [{
            name      = "gwapi-plugin-vol"
            mountPath = "/app/plugins/gateway-api"
          }]
          volumes = [{
            name     = "gwapi-plugin-vol"
            emptyDir = {}
          }]
          trafficRouterPlugins = {
            trafficRouterPlugins = yamlencode([{
              name     = "argoproj-labs/gatewayAPI"
              location = "file:///app/plugins/gateway-api/gatewayapi-plugin"
            }])
          }
        },
        var.addon_placement_enabled ? { tolerations = local.addon_tolerations } : {},
      )
      providerRBAC = {
        providers = {
          gatewayAPI = true
        }
      }
    })],
    var.argo_rollouts_helm_values,
  )

  depends_on = [
    helm_release.gateway_api_crds,
    helm_release.lb_controller,
  ]
}
