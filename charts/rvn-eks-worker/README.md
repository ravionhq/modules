# rvn-eks-worker

Ravion application chart for a long-running background worker on EKS.

Renders a Deployment, a Pod Identity ServiceAccount, optionally a
HorizontalPodAutoscaler, and optionally an ExternalSecret. There is deliberately
**no Service, no Ingress, no TargetGroupBinding, and no container port** — a
worker has no inbound network surface. A worker that serves an HTTP health
endpoint can opt into readiness and startup probes against it.

The image / env / resources / secrets surface is identical to
[`rvn-eks-web`](../rvn-eks-web), so an app can move between the two shapes
without rewriting those values.

Chart version `0.9.1`. See [compatibility policy](../README.md#values-schema-is-a-public-api).

## Usage

```yaml
source:
  type: inline
  repo: https://github.com/ravionhq/modules
  branch: main
  ref: rvn-eks@0.1.0
  chart: charts/rvn-eks-worker
```

```yaml
image:
  repository: 123456789012.dkr.ecr.us-east-1.amazonaws.com/my-app
  tag: v1.2.3
args: ["worker", "--queue=default"]
env:
  - name: QUEUE
    value: default
```

## Deploy config → values mapping

| Deploy config | Chart value | Notes |
|---------------|-------------|-------|
| Image | `image.repository` + `image.tag`, or `image.digest` | A digest wins over a tag. |
| Start command | `command` / `args` | |
| CPU / memory | `resources.requests`, `resources.limits` | |
| Environment variables | `env` — `[{name, value}]` | |
| Secrets | `ravion.secrets` — references only | See [the secrets contract](../README.md#the-secrets-contract). |
| Instance count | `replicaCount`, or `autoscaling.*` | `replicaCount` is omitted from the Deployment when the HPA is enabled. |
| IAM role | `serviceAccount.name` | The name the Pod Identity association targets. |

## Values

### Image and command

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `image.repository` | string | `""` | Image repository. **Required.** |
| `image.tag` | string | `""` | Required unless `image.digest` is set. |
| `image.digest` | string | `""` | `sha256:…` digest. Takes precedence over `tag`. |
| `image.pullPolicy` | string | `IfNotPresent` | |
| `imagePullSecrets` | list | `[]` | |
| `command` | list(string) | `[]` | Overrides the image ENTRYPOINT. |
| `args` | list(string) | `[]` | Overrides the image CMD. |
| `env` | list | `[]` | `[{name, value}]`. Non-secret variables only. |

### Scale and scheduling

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `replicaCount` | int | `1` | Ignored when `autoscaling.enabled`. |
| `autoscaling.enabled` | bool | `false` | |
| `autoscaling.minReplicas` | int | `1` | |
| `autoscaling.maxReplicas` | int | `10` | |
| `autoscaling.targetCPUUtilizationPercentage` | int/null | `70` | |
| `autoscaling.targetMemoryUtilizationPercentage` | int/null | `null` | |
| `strategy.type` | string | `RollingUpdate` | Or `Recreate`. |
| `strategy.maxSurge` | string/int | `100%` | Full replacement set; lower to limit temporary capacity. |
| `strategy.maxUnavailable` | string/int | `0` | |
| `minReadySeconds` | int | `10` | Seconds a new pod must stay Ready, without restarting, before the rollout counts it as available and removes an old pod. Without a readiness probe a pod is Ready as soon as its container runs, so this is what stops a worker that crashes shortly after starting from replacing every healthy pod. At most `599`: Kubernetes requires the progress deadline (default `600`) to be greater. |
| `podDisruptionBudget.enabled` | bool | `true` | Render a `policy/v1` PodDisruptionBudget (with `unhealthyPodEvictionPolicy: AlwaysAllow`) limiting voluntary disruptions such as node drains and autoscaler consolidation. A worker loses its in-flight work when it is evicted, so a fleet drained at once loses all of it. Skipped when the replica floor (`autoscaling.minReplicas`, or `replicaCount`) is not greater than `minAvailable`, because such a budget allows no evictions and blocks every drain. |
| `podDisruptionBudget.minAvailable` | int | `1` | Pods that must stay available during a voluntary disruption. |
| `revisionHistoryLimit` | int | `10` | |
| `terminationGracePeriodSeconds` | int | `30` | Time to drain in-flight work before SIGKILL. |
| `resources.requests` | map | `{cpu: 100m, memory: 256Mi}` | |
| `resources.limits` | map | `{memory: 512Mi}` | Each request must be at most the limit for the same resource; the chart refuses to render otherwise. |
| `nodeSelector` | map | `{}` | |
| `tolerations` | list | `[]` | |
| `affinity` | map | `{}` | |
| `topologySpread.enabled` | bool | `true` | Render one zone spread constraint on this chart's pods so workers run in every zone. |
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
| `spotBurst.scaleDown.stabilizationWindowSeconds` | int | `600` | Seconds of lower demand before the Spot pool starts shrinking; `0`–`3600`. |
| `spotBurst.scaleDown.podsPerPeriod` | int | `2` | Most Spot pods removed per period; minimum `1`. |
| `spotBurst.scaleDown.percentPerPeriod` | int | `25` | Most of the Spot pool, in percent, removed per period; `1`–`100`. The smaller of this and `podsPerPeriod` applies (`selectPolicy: Min`), and at least one pod is removed each period. |
| `spotBurst.scaleDown.periodSeconds` | int | `60` | Length of a scale-down period; `1`–`1800`. |

When `spotBurst.minReplicas` is zero, choose a zero-independent signal, such as external queue depth. Configure any trigger authentication separately: referenced `TriggerAuthentication`, `ClusterTriggerAuthentication`, and Kubernetes Secrets must already exist. Do not put credential values in trigger metadata; the add-ons module grants no metric-source permissions.

Prometheus triggers are sized against the Spot pool alone. A trigger's demand is usually served by every pod, the baseline included, so for each `prometheus` trigger with the default `AverageValue` metric type the chart renders the query as `clamp_min((query) - baselineReplicas * threshold, 0)`. Keep `threshold` at what one pod handles, and KEDA asks only for pods beyond the baseline. Set `subtractBaseline: false` on a trigger whose metric already leaves out what running pods serve, such as a backlog of waiting work. The chart refuses to render a subtracted trigger without a numeric `threshold`. The query must return an instant vector, as KEDA's Prometheus scaler requires. Other scaler types, and `Value` or `Utilization` metric types, are passed through unchanged.

The EKS add-ons module installs KEDA 2.20.2 by default when selected. Its published Kubernetes test matrix covers 1.33–1.35; verify newer versions, including 1.36, in staging. Spot availability is not guaranteed and each active pod incurs compute cost. The Spot pool reuses the same image and pod configuration; review duplicate job processing and idempotency, and do not expect the feature to migrate application code or configuration automatically.

### Identity, metadata, storage

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `serviceAccount.create` | bool | `true` | |
| `serviceAccount.name` | string | `""` | Defaults to the release fullname. The name the Pod Identity association targets; no IRSA annotation is emitted. |
| `serviceAccount.annotations` | map | `{}` | |
| `serviceAccount.automountServiceAccountToken` | bool | `true` | |
| `nameOverride` / `fullnameOverride` | string | `""` | |
| `commonLabels` | map | `{}` | |
| `annotations` | map | `{}` | On the Deployment object. |
| `podAnnotations` / `podLabels` | map | `{}` | |
| `podSecurityContext` / `securityContext` | map | `{}` | |
| `volumes` / `volumeMounts` | list | `[]` | |

### Health checks

Off by default. The container declares no named port, so `port` is a number.
There is no liveness probe: a worker reports a fatal error by exiting.

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `probes.readiness.enabled` | bool | `false` | HTTP `GET` that decides when a pod is Ready and counts toward a rollout. |
| `probes.readiness.path` | string | `/` | |
| `probes.readiness.port` | int/null | `null` | Required when enabled. |
| `probes.readiness.initialDelaySeconds` | int | `0` | |
| `probes.readiness.periodSeconds` | int | `5` | |
| `probes.readiness.timeoutSeconds` | int | `5` | |
| `probes.readiness.failureThreshold` | int | `3` | |
| `probes.readiness.successThreshold` | int | `1` | |
| `probes.startup.enabled` | bool | `false` | Restart a container whose endpoint never succeeds. |
| `probes.startup.path` | string | `""` | Defaults to the readiness path. |
| `probes.startup.port` | int/null | `null` | Defaults to the readiness port. |
| `probes.startup.periodSeconds` | int | `5` | |
| `probes.startup.timeoutSeconds` | int | `5` | |
| `probes.startup.failureThreshold` | int | `30` | About 150 seconds at the 5-second period. |

### Secrets

| Value | Type | Default | Description |
|-------|------|---------|-------------|
| `ravion.secrets` | list | `[]` | References only: `[{name, provider, key, property?, version?}]`. |
| `ravion.secretStores.kind` | string | `ClusterSecretStore` | |
| `ravion.secretStores.secretsManager` | string | `ravion-aws` | |
| `ravion.secretStores.parameterStore` | string | `ravion-aws-parameter-store` | |
| `ravion.secretRefreshInterval` | string | `1h` | |

Full contract: [the charts README](../README.md#the-secrets-contract).

## Not included

No liveness probe. A worker that stops making progress without exiting is
better caught by its own watchdog than by an HTTP check that a stuck worker
can still answer.
