# rvn-eks-web

Ravion application chart for a long-running HTTP workload on EKS.

Renders a Deployment, a ClusterIP Service, a Pod Identity ServiceAccount,
optionally a HorizontalPodAutoscaler, optionally a PodDisruptionBudget, optionally one TargetGroupBinding per
supplied target group ARN, and optionally an ExternalSecret. **It never renders
an Ingress** — see [the charts README](../README.md#load-balancing-rvn-eks-web).

Chart version `0.4.0`. See [compatibility policy](../README.md#values-schema-is-a-public-api).

## Usage

Deployed by the Ravion runner from an inline chart source:

```yaml
source:
  type: inline
  repo: https://github.com/ravionhq/modules
  branch: main
  ref: rvn-eks@0.1.0
  chart: charts/rvn-eks-web
```

Minimal values — a container, a port, and a health check:

```yaml
image:
  repository: 123456789012.dkr.ecr.us-east-1.amazonaws.com/my-app
  tag: v1.2.3
containerPort: 3000
probes:
  liveness:
    path: /healthz
  readiness:
    path: /healthz
```

Locally:

```bash
helm template my-app charts/rvn-eks-web --values charts/rvn-eks-web/ci/full-values.yaml
```

## Deploy config → values mapping

| Deploy config | Chart value | Notes |
|---------------|-------------|-------|
| Image | `image.repository` + `image.tag`, or `image.digest` | A digest wins over a tag. One of the two is required. |
| Port | `containerPort` | Rendered as the container port named `http`; the Service and all probes default to it. |
| Health check path | `probes.liveness.path`, `probes.readiness.path` | Both default to `/`. |
| Health check timings | `probes.*.initialDelaySeconds`, `.periodSeconds`, `.timeoutSeconds`, `.failureThreshold` | |
| Ingress allow-list | `networkPolicy.enabled`, `networkPolicy.ingress.fromReleases`, `.fromNamespaces`, `.fromCIDRs` | Renders a NetworkPolicy admitting only the listed releases (same namespace), namespaces and CIDRs on the container port. Needs NetworkPolicy enforcement in the cluster. Release peers are matched by pod label, so the namespace is the trust boundary: anyone who can create pods in it can impersonate an allowed release. |
| Egress allow-list | `networkPolicy.egress.enabled`, `networkPolicy.egress.to` — `[{release, namespace, cidr, ports, protocol}]` | Renders a second NetworkPolicy (`<fullname>-egress`, Egress only) letting the pods connect only to kube-dns in `kube-system` (UDP/TCP 53) and the listed destinations. Each destination is a release (this namespace, or `namespace` when also set), a whole `namespace`, or a `cidr`, with optional `ports` (all when empty) and `protocol` (TCP). Name in-cluster services by release or namespace, not by Service ClusterIP; on the AWS VPC CNI the ClusterIP is allowed only when the Service's selector contains every label the rule selects (a release peer selects `app.kubernetes.io/instance`). DNS is not exempt, hence the built-in kube-dns rule. Off by default; ingress is unaffected. Replies to connections the pods accepted (load balancer, probes) are expected to pass because the VPC CNI agent tracks connections, but AWS does not document this: after enabling it, confirm load balancer health and inspect the policy's PolicyEndpoint, and with `--enable-policy-event-logs=true` on the agent watch `network_policy_drop_count_total{direction="egress"}` on its `:8162` metrics. |
| CPU / memory | `resources.requests`, `resources.limits` | Passed through verbatim as Kubernetes quantities. |
| Environment variables | `env` — `[{name, value}]` | Values are always quoted, so numeric-looking values stay strings. |
| Secrets | `ravion.secrets` — references only | See [the secrets contract](../README.md#the-secrets-contract). |
| Instance count | `replicaCount`, or `autoscaling.*` | `replicaCount` is omitted from the Deployment when the HPA is enabled, so the HPA owns scale. |
| Load balancer attachment | `targetGroupArns` | ARNs of Terraform-owned target groups. |
| IAM role | `serviceAccount.name` | The name the Pod Identity association targets. |

## Values

### Image and command

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `image.repository` | string | `""` | Image repository. **Required.** |
| `image.tag` | string | `""` | Image tag. Required unless `image.digest` is set. |
| `image.digest` | string | `""` | `sha256:…` digest. Takes precedence over `tag`. |
| `image.pullPolicy` | string | `IfNotPresent` | `Always`, `IfNotPresent`, or `Never`. |
| `imagePullSecrets` | list | `[]` | e.g. `[{name: ecr-creds}]`. |
| `command` | list(string) | `[]` | Overrides the image ENTRYPOINT. |
| `args` | list(string) | `[]` | Overrides the image CMD. |
| `env` | list | `[]` | `[{name, value}]`. Non-secret variables only. |

### Networking

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `containerPort` | int | `8080` | Port the app listens on; exposed as the port named `http`. |
| `service.port` | int | `80` | Port the Service exposes. The TargetGroupBinding references it. |
| `service.targetPort` | string/int | `""` | Container port name or number. Defaults to `http`. |
| `service.type` | string | `ClusterIP` | |
| `service.annotations` | map | `{}` | |
| `service.appProtocol` | string | `""` | e.g. `http`, `grpc`. |
| `service.trafficDistribution` | string | `PreferClose` | Route in-cluster callers to same-zone pods when any exist, else any zone. Needs Kubernetes 1.31+. Set `""` to spread evenly across zones. |
| `targetGroupArns` | list(string) | `[]` | Terraform-owned target group ARNs. One TargetGroupBinding per entry; none render when empty. |
| `targetGroupBinding.targetType` | string | `ip` | Must match the target group's `target_type`. |
| `targetGroupBinding.vpcId` | string | `""` | Only needed for a cross-VPC target group. |
| `targetGroupBinding.podReadinessGate` | bool | `true` | Add one AWS Load Balancer Controller readiness gate (`target-health.elbv2.k8s.aws/<binding name>`) per TargetGroupBinding to the pod spec. A pod is Ready only once it is healthy in the target group, so a rolling update keeps old pods until their replacements serve load balancer traffic. The gate is declared directly, so the namespace needs no injection label. Rollouts take longer by the target group's healthy-threshold time. |

### Health checks

Each of `probes.liveness`, `probes.readiness`, `probes.startup` takes the same
shape. Liveness and readiness are on by default; startup is off.

| Value | Type | Default (liveness / readiness / startup) | Description |
|-------|------|------------------------------------------|-------------|
| `probes.<p>.enabled` | bool | `true` / `true` / `false` | |
| `probes.<p>.path` | string | `/` / `/` / `""` | Startup falls back to the readiness path. |
| `probes.<p>.port` | string/int | `""` | Defaults to the `http` port. |
| `probes.<p>.initialDelaySeconds` | int | `10` / `0` / `0` | |
| `probes.<p>.periodSeconds` | int | `10` / `1` / `5` | |
| `probes.<p>.timeoutSeconds` | int | `5` | |
| `probes.<p>.failureThreshold` | int | `3` / `30` / `30` | Readiness allows about 30 seconds of failed checks at its 1-second period. |
| `probes.readiness.successThreshold` | int | `1` | Readiness only. |

### Scale and scheduling

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `replicaCount` | int | `2` | Ignored when `autoscaling.enabled`. Two by default: with one, any pod stop is an outage. |
| `autoscaling.enabled` | bool | `false` | |
| `autoscaling.minReplicas` | int | `2` | Two by default, as for `replicaCount`. |
| `autoscaling.maxReplicas` | int | `10` | |
| `autoscaling.targetCPUUtilizationPercentage` | int/null | `70` | Set `null` to drop the CPU metric. |
| `autoscaling.targetMemoryUtilizationPercentage` | int/null | `null` | Set a number to add a memory metric. |
| `strategy.type` | string | `RollingUpdate` | Or `Recreate`. |
| `strategy.maxSurge` | string/int | `100%` | Full replacement set; lower to limit temporary capacity. |
| `strategy.maxUnavailable` | string/int | `0` | Zero-downtime by default. |
| `revisionHistoryLimit` | int | `10` | |
| `terminationGracePeriodSeconds` | int | `30` | Seconds a pod has to shut down after SIGTERM, including any preStop sleep. Raise it for services that drain long-lived connections. |
| `lifecycle.preStopSleepSeconds` | int | `10` | Native preStop `sleep` on the main container, run before SIGTERM so the load balancer controller can deregister the pod and no new connections arrive while it drains. `0` renders no hook. Must be less than `terminationGracePeriodSeconds` (enforced at render time). Skipped on Kubernetes older than 1.30, which lacks the sleep action. |
| `podDisruptionBudget.enabled` | bool | `true` | Render a `policy/v1` PodDisruptionBudget (with `unhealthyPodEvictionPolicy: AlwaysAllow`) limiting voluntary disruptions such as node drains. Skipped when the replica floor (`autoscaling.minReplicas`, or `replicaCount`) is not greater than `minAvailable`, because such a budget allows no evictions and blocks every drain. |
| `podDisruptionBudget.minAvailable` | int | `1` | Pods that must stay available during a voluntary disruption. |
| `resources.requests` | map | `{cpu: 100m, memory: 256Mi}` | |
| `resources.limits` | map | `{memory: 512Mi}` | No CPU limit by default, to avoid throttling. |
| `nodeSelector` | map | `{}` | |
| `tolerations` | list | `[]` | |
| `affinity` | map | `{}` | |
| `topologySpread.enabled` | bool | `true` | Render one zone spread constraint on this chart's pods so each zone has a local endpoint. |
| `topologySpread.nodeSpread` | bool | `true` | Also spread across nodes (`kubernetes.io/hostname`). Uses the same `maxSkew` and `whenUnsatisfiable`: with the default `ScheduleAnyway` it is a preference, and replicas can still share a node when it is the only eligible one. Set `whenUnsatisfiable: DoNotSchedule` to require separate nodes. |
| `topologySpread.maxSkew` | int | `1` | |
| `topologySpread.whenUnsatisfiable` | string | `ScheduleAnyway` | Or `DoNotSchedule` for a hard requirement. |
| `topologySpreadConstraints` | list | `[]` | Explicit constraints. When non-empty, replaces the default zone spread. |

### KEDA Spot burst

`spotBurst.enabled` keeps the baseline Deployment on On-Demand capacity and adds a separate Spot-only Deployment controlled by a KEDA `ScaledObject`. The fixed baseline uses `spotBurst.baselineReplicas`; the Spot pool starts at `spotBurst.minReplicas` and scales up to `spotBurst.maxReplicas`. The ordinary CPU/memory HPA is not rendered while burst mode is enabled. A new Spot Deployment renders with the configured minimum. On Helm upgrades, an owned live replica count is preserved unless below that minimum; counts above the maximum are left for KEDA to reconcile. Offline renders show the configured minimum, and the deployment identity needs permission to read Deployments in the release namespace. When the minimum is zero, zero replicas do not exercise the new Spot image; verify activation and readiness separately in staging. Turning burst mode off removes its Deployment and `ScaledObject` and restores the ordinary single-pool scaling behavior.

Scale-down is rate limited. Without limits, the HorizontalPodAutoscaler that KEDA manages removes every excess pod in one step once its stabilization window passes, so a pool at its maximum drops straight to its minimum even if work is still queued. `spotBurst.scaleDown` keeps the window and then removes at most `podsPerPeriod` pods or `percentPerPeriod` percent of the pool each `periodSeconds`, whichever is fewer. Scale-up keeps the Kubernetes default.

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `spotBurst.enabled` | bool | `false` | Enable the optional second pool; requires KEDA in the EKS add-ons module. |
| `spotBurst.kedaEnabled` | bool | `false` | KEDA prerequisite reported by the selected add-ons module. |
| `spotBurst.baselineReplicas` | int | `2` | Fixed On-Demand replica floor; minimum `1`. |
| `spotBurst.minReplicas` | int | `0` | Minimum number of KEDA-managed Spot replicas; must not exceed `maxReplicas`. |
| `spotBurst.maxReplicas` | int | `8` | Maximum KEDA-managed Spot replicas; minimum `1`. |
| `spotBurst.pollingInterval` | int | `30` | KEDA polling interval in seconds; minimum `1`. |
| `spotBurst.cooldownPeriod` | int | `300` | KEDA cooldown in seconds before scaling the Spot pool to zero; applies only when `minReplicas` is `0`. Minimum `0`. |
| `spotBurst.triggers` | list | `[]` | Required when enabled. If `minReplicas` is zero, a trigger must work at zero Spot replicas; CPU or memory alone cannot wake it. |
| `spotBurst.triggers[].subtractBaseline` | bool | `true` | For `prometheus` `AverageValue` triggers, subtract `baselineReplicas * threshold` from the query, clamped at 0. Set `false` for a metric that already leaves out what running pods serve, such as a backlog. Removed before the trigger reaches KEDA. |
| `spotBurst.fallback.enabled` | bool | `true` | When KEDA cannot read the triggers' metrics (for example while Prometheus is down), keep every running Spot pod and never fewer than `fallback.replicas`, instead of freezing at the current count. Not rendered for CPU, memory or `Utilization` triggers, which KEDA does not support it for. |
| `spotBurst.fallback.failureThreshold` | int | `3` | Consecutive failed metric reads before the fallback applies; minimum `1`. |
| `spotBurst.fallback.replicas` | int or null | `null` | Spot pods kept at least while metrics fail; `null` means `maxReplicas`, and values above it are capped at it. |
| `spotBurst.scaleDown.stabilizationWindowSeconds` | int | `300` | Seconds of lower demand before the Spot pool starts shrinking; `0`–`3600`. |
| `spotBurst.scaleDown.podsPerPeriod` | int | `2` | Most Spot pods removed per period; minimum `1`. |
| `spotBurst.scaleDown.percentPerPeriod` | int | `25` | Most of the Spot pool, in percent, removed per period; `1`–`100`. The smaller of this and `podsPerPeriod` applies (`selectPolicy: Min`), and at least one pod is removed each period. |
| `spotBurst.scaleDown.periodSeconds` | int | `60` | Length of a scale-down period; `1`–`1800`. |

When `spotBurst.minReplicas` is zero, choose a zero-independent signal, such as external queue depth or shared ingress demand. Configure any trigger authentication separately: referenced `TriggerAuthentication`, `ClusterTriggerAuthentication`, and Kubernetes Secrets must already exist. Do not put credential values in trigger metadata; the add-ons module grants no metric-source permissions.

Prometheus triggers are sized against the Spot pool alone. A trigger's demand is usually served by every pod, the baseline included, so for each `prometheus` trigger with the default `AverageValue` metric type the chart renders the query as `clamp_min((query) - baselineReplicas * threshold, 0)`. Keep `threshold` at what one pod handles, and KEDA asks only for pods beyond the baseline. Set `subtractBaseline: false` on a trigger whose metric already leaves out what running pods serve, such as a backlog of waiting work. The chart refuses to render a subtracted trigger without a numeric `threshold`. The query must return an instant vector, as KEDA's Prometheus scaler requires. Other scaler types, and `Value` or `Utilization` metric types, are passed through unchanged.

The EKS add-ons module installs KEDA 2.20.2 by default when selected. Its published Kubernetes test matrix covers 1.33–1.35; verify newer versions, including 1.36, in staging. Spot availability is not guaranteed and each active pod incurs compute cost. The Spot pool reuses the same image and pod configuration; review duplicate web request handling or worker concurrency and do not expect the feature to migrate application code or configuration automatically.

### Identity, metadata, storage

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `serviceAccount.create` | bool | `true` | |
| `serviceAccount.name` | string | `""` | Defaults to the release fullname. This is the name the Pod Identity association targets. No IRSA annotation is emitted. |
| `serviceAccount.annotations` | map | `{}` | |
| `serviceAccount.automountServiceAccountToken` | bool | `true` | |
| `nameOverride` / `fullnameOverride` | string | `""` | |
| `commonLabels` | map | `{}` | Applied to every object; never to the immutable selector. |
| `annotations` | map | `{}` | On the Deployment object. |
| `podAnnotations` / `podLabels` | map | `{}` | |
| `podSecurityContext` / `securityContext` | map | `{}` | Pod- and container-level. |
| `volumes` / `volumeMounts` | list | `[]` | |

### Secrets

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `ravion.secrets` | list | `[]` | References only: `[{name, provider, key, property?, version?}]`. |
| `ravion.secretStores.kind` | string | `ClusterSecretStore` | Or `SecretStore`. |
| `ravion.secretStores.secretsManager` | string | `ravion-aws` | Store for `secretsManager` entries. |
| `ravion.secretStores.parameterStore` | string | `ravion-aws-parameter-store` | Store for `parameterStore` entries. |
| `ravion.secretRefreshInterval` | string | `1h` | How often ESO re-reads the remote values. |

Full contract: [the charts README](../README.md#the-secrets-contract).
