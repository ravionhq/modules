################################################################################
# Workload release teardown
#
# Ravion installs the workload's Helm release from the deploy path, not from
# Terraform. Destroying this stack has to remove that release all the same,
# otherwise the pods keep running and pulling from a registry that is about to
# disappear, and the LoadBalancer Service keeps holding the public IP, which
# Azure then refuses to delete.
#
# This resource owns nothing while the stack is alive. Its only job is the
# destroy-time provisioner below, which runs `helm uninstall` on the release
# this stack was created for, BEFORE the resources it depends on are
# destroyed: Terraform destroys dependents first.
#
# Everything the provisioner needs is captured in `input` at apply time and
# read back from state at destroy time, so a release is removed under the
# identity it was installed with even if the module's inputs changed since.
# No credential is stored: the provisioner gets Microsoft Entra tokens for the
# identity running the destroy (the Azure CLI when installed, otherwise the
# instance metadata service of the runner VM, as the runner's managed
# identity), the same identity the AKS Add-ons stack uses. It reads the API
# server address and CA from the cluster's user kubeconfig, which holds no
# credential on a cluster with local accounts disabled, and authenticates to
# the API server with a token for the AKS Microsoft Entra server application.
# The runner image ships neither helm nor az reliably, so a pinned helm is
# downloaded when none is on PATH and verified against the checksum published
# beside it.
################################################################################

resource "terraform_data" "workload_release" {
  count = var.workload_release_cleanup_enabled ? 1 : 0

  # Destroyed first, so the release (and the web chart's LoadBalancer Service,
  # which holds the public IP through a load balancer frontend) is gone before
  # Terraform deletes the IP, the registry or the Workload Identity grants.
  depends_on = [
    azurerm_container_registry.this,
    azurerm_role_assignment.container_registry_kubelet_pull,
    azurerm_container_registry_task.cleanup,
    azurerm_public_ip.load_balancer,
    azurerm_role_assignment.load_balancer_public_ip,
    azurerm_role_assignment.load_balancer_subnet,
    azurerm_user_assigned_identity.workload,
    azurerm_federated_identity_credential.workload,
    azurerm_role_assignment.workload,
  ]

  input = {
    subscription_id     = var.azure_subscription_id
    resource_group_name = var.resource_group_name
    cluster_name        = var.cluster_name
    client_id           = data.azurerm_client_config.current.client_id
    release_name        = var.release_name
    release_namespace   = var.release_namespace
    helm_version        = var.workload_release_helm_version
    uninstall_timeout   = var.workload_release_uninstall_timeout
  }

  # A different release identity is a different release: replacing the
  # resource runs the destroy provisioner for the old name/namespace.
  triggers_replace = {
    cluster_name      = var.cluster_name
    release_name      = var.release_name
    release_namespace = var.release_namespace
    # The LoadBalancer Service holds the public IP, and Azure refuses to
    # delete an attached IP. When the IP is removed or replaced (a scheme
    # change, for one), replacing this resource uninstalls the release first;
    # the next deploy installs it again with the new address.
    public_ip_id = one(azurerm_public_ip.load_balancer[*].id)
  }

  lifecycle {
    precondition {
      condition = alltrue([
        var.cluster_name != null,
        var.release_name != null,
        var.release_namespace != null,
      ])
      error_message = "workload_release_cleanup_enabled requires cluster_name, release_name and release_namespace."
    }
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["/bin/sh", "-c"]

    environment = {
      SUBSCRIPTION_ID   = self.input.subscription_id
      RESOURCE_GROUP    = self.input.resource_group_name
      CLUSTER_NAME      = self.input.cluster_name
      APPLY_CLIENT_ID   = self.input.client_id
      RELEASE_NAME      = self.input.release_name
      RELEASE_NAMESPACE = self.input.release_namespace
      HELM_VERSION      = self.input.helm_version
      UNINSTALL_TIMEOUT = self.input.uninstall_timeout
    }

    command = <<-EOT
      set -eu

      log() { echo "workload_release: $*"; }

      # Microsoft's fixed application ID for the AKS Microsoft Entra server,
      # the audience of every Kubernetes API token.
      AKS_SERVER_APP_ID=6dae42f8-4368-4678-94ff-3960e28e3630
      CLIENT_ID="$${ARM_CLIENT_ID:-$APPLY_CLIENT_ID}"

      token() {
        if command -v az >/dev/null 2>&1; then
          az account get-access-token --resource "$1" --query accessToken -o tsv
        else
          curl -fsS -H 'Metadata: true' \
            "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=$1&client_id=$CLIENT_ID" |
            sed -n 's/.*"access_token" *: *"\([^"]*\)".*/\1/p'
        fi
      }

      ARM_TOKEN="$(token https://management.azure.com/ || true)"
      if [ -z "$ARM_TOKEN" ]; then
        echo "workload_release: no Microsoft Entra token (install the Azure CLI or run on an Azure runner) to remove Helm release $RELEASE_NAME from cluster $CLUSTER_NAME" >&2
        exit 1
      fi

      CLUSTER_URL="https://management.azure.com/subscriptions/$SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.ContainerService/managedClusters/$CLUSTER_NAME"

      # A cluster that no longer exists has no release to remove. This is the
      # ordinary case when the cluster stack was destroyed before the
      # workload stack, and it is a success: the release is gone.
      STATUS="$(curl -sS -o /dev/null -w '%%{http_code}' -H "Authorization: Bearer $ARM_TOKEN" \
        "$CLUSTER_URL?api-version=2024-09-01")"
      if [ "$STATUS" = "404" ]; then
        log "cluster $CLUSTER_NAME no longer exists; nothing to uninstall"
        exit 0
      fi

      WORKDIR="$(mktemp -d)"
      trap 'rm -rf "$WORKDIR"' EXIT

      # The user kubeconfig carries the API server address and CA, and no
      # credential: local accounts are disabled on Ravion AKS clusters.
      curl -fsS -X POST -H "Authorization: Bearer $ARM_TOKEN" -H 'Content-Length: 0' \
        "$CLUSTER_URL/listClusterUserCredential?api-version=2024-09-01" |
        sed -n 's/.*"value" *: *"\([^"]*\)".*/\1/p' | base64 -d >"$WORKDIR/user-kubeconfig"
      SERVER="$(sed -n 's/^ *server: *//p' "$WORKDIR/user-kubeconfig" | head -n 1)"
      CA_DATA="$(sed -n 's/^ *certificate-authority-data: *//p' "$WORKDIR/user-kubeconfig" | head -n 1)"
      if [ -z "$SERVER" ] || [ -z "$CA_DATA" ]; then
        echo "workload_release: could not read the API server of cluster $CLUSTER_NAME" >&2
        exit 1
      fi

      KUBE_TOKEN="$(token "$AKS_SERVER_APP_ID")"
      if [ -z "$KUBE_TOKEN" ]; then
        echo "workload_release: no Kubernetes API token for cluster $CLUSTER_NAME" >&2
        exit 1
      fi

      HELM="$(command -v helm 2>/dev/null || true)"
      if [ -z "$HELM" ]; then
        OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
        case "$(uname -m)" in
          x86_64|amd64) ARCH=amd64 ;;
          aarch64|arm64) ARCH=arm64 ;;
          *) echo "workload_release: unsupported architecture $(uname -m)" >&2; exit 1 ;;
        esac
        ARCHIVE="helm-$HELM_VERSION-$OS-$ARCH.tar.gz"
        log "helm not on PATH; downloading $ARCHIVE"
        curl -fsSL -o "$WORKDIR/$ARCHIVE" "https://get.helm.sh/$ARCHIVE"
        curl -fsSL -o "$WORKDIR/$ARCHIVE.sha256sum" "https://get.helm.sh/$ARCHIVE.sha256sum"
        (cd "$WORKDIR" && sha256sum -c "$ARCHIVE.sha256sum" >/dev/null)
        tar -xzf "$WORKDIR/$ARCHIVE" -C "$WORKDIR" "$OS-$ARCH/helm"
        HELM="$WORKDIR/$OS-$ARCH/helm"
      fi

      # The token is written only to this temporary directory, which is
      # removed on exit.
      KUBECONFIG="$WORKDIR/kubeconfig"
      umask 077
      cat >"$KUBECONFIG" <<KUBECONFIG_EOF
      apiVersion: v1
      kind: Config
      clusters:
        - name: aks
          cluster:
            server: $SERVER
            certificate-authority-data: $CA_DATA
      users:
        - name: runner
          user:
            token: $KUBE_TOKEN
      contexts:
        - name: aks
          context:
            cluster: aks
            user: runner
      current-context: aks
      KUBECONFIG_EOF
      export KUBECONFIG

      # --ignore-not-found makes a re-run of a partially completed destroy a
      # no-op rather than a failure. --wait holds until the workload's objects
      # are actually gone, so the public IP is released by the load balancer
      # and the registry is not deleted from under pods still pulling from it.
      log "uninstalling Helm release $RELEASE_NAME from namespace $RELEASE_NAMESPACE on $CLUSTER_NAME"
      "$HELM" uninstall "$RELEASE_NAME" \
        --namespace "$RELEASE_NAMESPACE" \
        --ignore-not-found \
        --wait \
        --timeout "$UNINSTALL_TIMEOUT"
      log "release $RELEASE_NAME removed"
    EOT
  }
}
