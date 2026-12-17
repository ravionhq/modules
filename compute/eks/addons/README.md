# EKS Add-ons

Selectable add-ons for an existing EKS cluster, each toggled independently:

| Add-on | Toggle | Default | What it creates |
|---|---|---|---|
| **KEDA** | `keda_enabled` | `false` | Operator, external metrics API server, admission webhooks and CRDs from the official KEDA Helm chart; workload triggers are separate |
| **cert-manager** | `cert_manager_enabled` | `false` | Controller, webhook, CA injector and CRDs from the official Jetstack Helm chart; Issuers and Certificates are separate |
| **Karpenter** | `karpenter_enabled` | `true` | Controller + node IAM roles, Pod Identity association, instance profile, EKS access entry, SQS interruption queue, EventBridge rules (via `modules/eks_karpenter`), plus the `karpenter-crd` and `karpenter` Helm charts and optional default and static Spot warm NodePools |
| **AWS Load Balancer Controller** | automatic with any load balancer, or `aws_load_balancer_controller_enabled` opt-in | `false` | `aws-load-balancer-controller` Helm chart wired to the Pod Identity role created by the `compute/eks` composite; registers workload pods into shared load balancer target groups (`TargetGroupBinding`); Ingress → ALB, LoadBalancer Service → NLB |
| **External Secrets Operator** | `eso_enabled` | `true` | `external-secrets` Helm chart + Pod Identity role scoped to Secrets Manager / Parameter Store reads, plus the cluster-scoped `ravion-aws` and `ravion-aws-parameter-store` `ClusterSecretStore`s |
| **EBS CSI driver** | `ebs_csi_driver_enabled` | `true` | `aws-ebs-csi-driver` EKS add-on + Pod Identity role, plus the local `charts/ebs-storage`: a default encrypted `gp3` StorageClass with volume expansion (`ebs_default_storage_class_enabled`) and online StatefulSet volume growth (`statefulset_volume_expansion_enabled`, Kubernetes 1.36+). See [EBS storage defaults](#ebs-storage-defaults) |
| **Workload logs** | `logs_providers` | `["loki"]` | Per destination. `loki`: an S3 bucket with a retention lifecycle rule, a Pod Identity role scoped to it, Loki in single-binary mode, and Grafana Alloy as a collection DaemonSet. `cloudwatch` and every vendor: an OpenTelemetry contrib DaemonSet with one exporter each. `[]` installs nothing |
| **Workload metrics** | `metrics_providers` | `["prometheus"]` | Per destination, all fed by one OpenTelemetry collector scraping a curated allow-list, and `kube-state-metrics`. `prometheus`: Prometheus on its own volume, with a Thanos sidecar, Query, Store Gateway and Compactor keeping its history in a dedicated S3 bucket through scoped Pod Identity roles. `mimir`: Grafana Mimir for clusters that outgrow one Prometheus, three copies of every sample and history in its own S3 bucket. `amp`: an Amazon Managed Prometheus workspace and a Pod Identity role scoped to `aps:RemoteWrite` on it. Vendors: one more exporter on the same collector. `cloudwatch`: the `amazon-cloudwatch-observability` add-on. `[]` installs nothing |
| **Workload traces** | `traces_destinations` | `[{ destination = "tempo" }]` | An OpenTelemetry collector of its own receiving OTLP at an in-cluster Service, with one exporter per destination. `tempo`: Tempo in the cluster, its blocks in a dedicated S3 bucket through a scoped Pod Identity role, on a persistent volume. `xray` and every vendor: an exporter each. `[]` installs nothing |
| **CloudWatch (Container Insights)** | `cloudwatch` in either provider list | not selected | `amazon-cloudwatch-observability` EKS add-on + Pod Identity role, with **Auto-Monitor off**: the Fluent Bit half only when it is a logs destination, the metrics agent only when it is a metrics destination |
| **Vendor credentials** | any vendor provider | not selected | One `ExternalSecret` per vendor (local `charts/observability-secrets`), materializing a Secrets Manager secret into a Kubernetes Secret the collectors read as environment variables |
| **Grafana read role** | `grafana_role_creation_enabled` | `false` | An IAM role trusted by `grafana.amazonaws.com` with query access to the AMP workspace — for Amazon Managed Grafana, which can read metrics but cannot reach in-cluster Loki |
| **In-cluster Grafana** | `grafana_enabled` | `false` | A Grafana release preprovisioned with a datasource per selected store: Loki, Prometheus through Thanos Query, Tempo, and AMP over SigV4 (with its own Pod Identity role). Optionally served on a shared ALB or through a Kubernetes Ingress, with Grafana's own sign-in providers |
| **Ravion Operator** | `ravion_operator_enabled` | `false` | Enrolls the cluster, stores its credential and installs the public `operator` chart. Supports optional digest-pinned executor Jobs, HA coordinators and explicit full-cluster management. |
| **Shared load balancers** | `public_alb_creation_enabled`, `private_alb_creation_enabled`, `public_nlb_creation_enabled`, `private_nlb_creation_enabled` | `false` | Terraform-managed ALBs/NLBs (via `networking/alb` and `networking/nlb`) that workloads attach to with the load balancer controller's `TargetGroupBinding` CRD, plus cluster security group ingress rules allowing each load balancer to reach pods |

The [`compute/eks`](..) composite intentionally creates none of these, so clusters only carry what they use. EBS CSI and Container Insights are native EKS add-ons installed purely through the AWS API. Karpenter, the AWS Load Balancer Controller, the External Secrets Operator, Ravion Operator, the metrics and logs pipelines, and the EBS storage defaults additionally install Helm charts, which are the only parts that need Kubernetes API connectivity.

> **Connectivity contract (Helm add-ons only):** the machine running Terraform must be able to reach the cluster's Kubernetes API endpoint. For private-endpoint clusters, run inside the cluster VPC with the composite's Ravion Runner security group (`ravion_runner_security_group_id` output) attached, and have the AWS CLI on PATH for `aws eks get-token`. With `karpenter_enabled`, `eso_enabled`, `aws_load_balancer_controller_enabled`, `ravion_operator_enabled`, and all four load balancer creation toggles off, no cluster connectivity is needed. `ravion_operator_enabled` additionally requires reachability to the Ravion API from the Terraform runner, because the `ravion` provider mints the agent's credential during the run — but nothing beyond the provider binary: no `curl`, no API-token input.
>
> **Authentication:** set `ravion_runner_role_arn` to the cluster's Ravion Runner role (`ravion_runner_role_arn` output of `compute/eks`) and `aws eks get-token` assumes it — the cluster module registers that role as an EKS access entry with cluster-admin, so per-run pipeline roles never need their own access entries. When null, the identity running Terraform is used directly and must already have cluster access.

Karpenter node roles do not grant Systems Manager access by default. Upgrading
detaches the previously default `AmazonSSMManagedInstanceCore` policy without
replacing nodes, unless explicitly included in
`karpenter_node_role_additional_managed_policy_arns`.

## Add-on placement

The controllers and stores this module installs (load balancer controller, External Secrets, KEDA, cert-manager, kube-state-metrics, the collectors, Loki, Prometheus, Thanos, Tempo, Grafana and Ravion Operator) are what a cluster needs to recover, so one Spot interruption must not take them all down. With `addon_placement_enabled` (the default) each one:

- requires On-Demand capacity: a managed node group with `eks.amazonaws.com/capacityType=ON_DEMAND` or a Karpenter node with `karpenter.sh/capacity-type=on-demand`;
- prefers the system node group identified by `system_node_labels` (the `rvn-eks-addons` definition sets `role=system`, the label the `compute/eks` composite gives that group), and falls back to On-Demand Karpenter capacity when it is full instead of staying Pending;
- tolerates `CriticalAddonsOnly`, so a system group reserved with that taint still runs them.

HA coordinators placed on distinct nodes are pinned to `system_node_labels` by node selector instead, because the Operator chart replaces affinity with its own per-node rule in that mode. The placement is its own values document ahead of each release's caller Helm values, so a caller document can replace it; set `addon_placement_enabled = false` before supplying your own affinity. DaemonSets (Alloy, the logs collector) are unaffected.

## Add-on resilience

Placement keeps the add-ons off Spot; `addon_resilience_enabled` (the default) keeps them running once placed. Without it, a Prometheus server that requested no memory was packed onto 2–4 GiB nodes, exhausted them and was OOM-killed and evicted in a loop, and every deploy that waited on a KEDA ScaledObject failed while it was down. With it:

- **Priority.** Controllers and stores run at `system-cluster-critical`, per-node agents (Alloy, the logs collector) at `system-node-critical`, so under pressure applications are evicted and preempted first. The logs collector also tolerates every taint, like Alloy.
- **Replicas and budgets.** KEDA (operator, metrics apiserver, webhooks), cert-manager (controller, webhook, cainjector), External Secrets (controller with leader election, webhook, cert controller) and Thanos Query and Store run two replicas, prefer distinct nodes, and keep one through any drain (`minAvailable: 1`). The load balancer controller keeps one through a drain. Collectors and kube-state-metrics stay single replicas: two would duplicate series.
- **Stores.** Prometheus, Loki, Tempo and the Thanos compactor carry `karpenter.sh/do-not-disrupt`, so consolidation never moves them mid-write.
- **Sizing.** Prometheus requests `prometheus_resources` (10Gi, equal to its limit, so the kubelet never evicts it first under memory pressure), has ten minutes to replay its WAL before liveness applies, bounds local retention at four fifths of its volume, and limits per-query samples and time. The remote-write exporter retries for ten minutes across a Prometheus restart. Controllers, webhooks, Grafana, kube-state-metrics and the Karpenter controller request what they use.
- **Nodes.** Karpenter's `nodeRepair` gate replaces nodes that stay NotReady, and the default NodePool launches nothing below `karpenter_default_node_pool.min_instance_memory_mib` (8 GiB; 0 removes the floor).

Each release gets this as its own values document after the placement and ahead of its caller Helm values, so a caller document can replace any of it; set `addon_resilience_enabled = false` before supplying your own replicas, budgets or priority classes.

### Highly available Prometheus

With Thanos on (`metrics_prometheus.s3_storage_enabled`, the default), Prometheus runs `prometheus_replicas` (2) replicas as a StatefulSet, each with its own volume. Nothing is dropped and nothing is split:

- every writer (the metrics collector, the OTLP collector, Tempo's metrics generator) sends every sample to every replica by its pod address, rather than through the load-balanced Service, which would leave each replica with part of the data;
- each replica labels its series `prometheus_replica=<pod name>`, and Thanos Query merges the copies into one answer, reaching every replica's sidecar through a headless Service;
- the replicas never share a node, prefer different zones, and a drain takes at most one (`maxUnavailable: 1`). One replica can crash, restart, replay its WAL or move while the other serves dashboards, Ravion and KEDA.

Each replica requests `prometheus_resources`, so two double that cost, and both upload their blocks to S3. Without Thanos, readers query Prometheus directly and a single replica runs, since two would answer differently. Moving an existing single Prometheus to two replaces its Deployment and volume with a StatefulSet: the samples not yet in an uploaded block, roughly the last one to three hours, are lost once; S3 history is untouched. Removing the StatefulSet, with the provider or by going back to one replica, deletes the replicas' volumes with it, so none are left billed; scaling down keeps them. Volumes left by a removal before 1.1.0 stay until their PersistentVolumeClaims are deleted by hand.

### Grafana Mimir

`mimir` in `metrics_providers` installs [Grafana Mimir](https://grafana.com/docs/mimir/latest/) (`mimir-distributed` 6.2.0, Mimir 3.2.0) for clusters that outgrow one Prometheus, which holds every series in one server's memory. Mimir spreads them across ingesters instead and adds more as a cluster grows. Prometheus remains the right choice for most clusters: Mimir runs about 18 pods where Prometheus and Thanos run 6.

- **Three copies of every sample.** Distributors write each sample to three ingesters. Two copies never share a node, and the copies spread across zones where they can. Set `metrics_mimir.zones` to three or more availability zones to pin one copy to each, so losing a zone loses nothing; this adds Grafana's rollout-operator, which drives the zoned rollouts.
- **No Kafka.** The chart's default ingest path runs Kafka; the module uses Mimir's classic path, which writes straight to the ingesters, so there is no extra stateful system to run.
- **Nothing is turned away.** Mimir's defaults cap a tenant at 150,000 series and 10,000 samples a second, and refuse late samples. The module lifts the series and rate caps, raises the label limits, and accepts samples up to 15 minutes late, which covers the collectors' ten-minute retries. Size the ingesters instead: `mimir_ingester_replicas` (three by default; every series is held by three of them, so more ingesters each hold less) and `mimir_ingester_resources` (6Gi each by default). Series from pods that have gone count too until a block is cut, so once an ingester holds half its memory limit in series (at 8KiB each, 393,216 for 6Gi) it compacts early and drops the inactive ones, and `GOMEMLIMIT` at 90% of the limit makes Go collect garbage harder before it. Both need `addon_resilience_enabled`, which applies the limit; without it they stay off. `mimir_ingester_max_series` optionally caps the series one ingester holds, so a burst of new series is refused and retried by the collectors instead of running every copy out of memory at once. Store-gateways request 2Gi with a 3Gi limit (`mimir_store_gateway_resources`). The chart would set their `GOMEMLIMIT` to the request, where a heap that outgrows it collects garbage continuously, so with `addon_resilience_enabled` the module sets it to 90% of the limit, as for ingesters. Ingesters and store-gateways never share a node with another replica of their own component.
- **History in S3.** Blocks go to a dedicated bucket (`ravion-mimir-<cluster>-<account>`, or `metrics_mimir.s3_bucket_name`) through one Pod Identity role; the compactor owns retention (`metrics_mimir.retention_days`, 365).
- **One tenant.** Multi-tenancy is off, so writers and readers need no `X-Scope-OrgID` header.
- **The same queries.** Writers push to `http://ravion-mimir-gateway.<namespace>.svc.cluster.local/api/v1/push`; readers query the `/prometheus` path (`mimir_endpoint`), the same PromQL as Prometheus. Ravion's Metrics tab, Grafana (`ravion-mimir`) and Tempo's service graph read it, and a KEDA prometheus trigger takes `mimir_endpoint` as its `serverAddress`.
- **Placement and protection.** Ingesters, store-gateways and the compactor run on the stateful add-on nodes with `karpenter.sh/do-not-disrupt`; with Karpenter that is usually three extra 16 GiB nodes. The other components run two replicas each with the add-ons. Every component is `system-cluster-critical`, behind the chart's budgets.
- **No ruler or Alertmanager**, since nothing here defines rules or alerts.

**Moving from Prometheus.** Select both: every sample then goes to both stores, Ravion keeps reading Prometheus, and nothing is lost. Once Mimir holds enough history, deselect `prometheus`. History already in the Thanos bucket is not copied; Mimir's `mimirtool backfill` can upload it.

Mimir needs Kubernetes 1.32 or later. Mimir itself is AGPL-3.0 (the chart is Apache-2.0); this module installs it unmodified.

### Nodes for the stores

With `addon_stateful_node_pool_enabled` (the default, when Karpenter and its default NodePool are on), Prometheus, Loki, Tempo and the Thanos compactor require a dedicated `addon-stateful` Karpenter NodePool: On-Demand, `m` and `r` instances of at least 16 GiB, tainted `ravion.com/addon-stateful=true:NoSchedule` so applications never compete with them for memory, and consolidated only once empty. Volumes are zonal, and Karpenter launches each store's node in its volume's zone. The pool costs at least one node, typically two with Prometheus' replicas on separate nodes.

The stores carry `karpenter.sh/do-not-disrupt`, which blocks their eviction. Without a bound, a store node that starts deleting (because it expired, drifted or was deleted by hand) waits for them forever: Karpenter launches a replacement beside it, both keep running, and the stuck deletion counts against the pool's disruption budget (10% of its nodes), so empty nodes stop being consolidated as well. The pool therefore has its own settings rather than the default pool's:

- **`addon_stateful_node_pool_termination_grace_period`** (`1h`): the longest a store node may take to drain. Karpenter honours `do-not-disrupt` until then and deletes what remains at the end, deleting early any pod whose own `terminationGracePeriodSeconds` would otherwise run past it, so each store still gets its full shutdown. It also lets drift replace a store node while a store runs on it, within the drift budget below. Null waits for the stores indefinitely, the behaviour before 1.7.0, and drift then never replaces a node a store runs on.
- **`addon_stateful_node_pool_expire_after`** (`Never`): how old a store node may get before Karpenter replaces it. Each replacement moves a store and replays its write-ahead log, so by default nodes are replaced only for a reason: a new AMI or NodePool template (drift), being emptied, or an EC2 retirement. Set a duration, such as `720h`, to also rotate them by age.

Since 1.9.0 the pool also has a disruption budget per reason instead of Karpenter's single 10% budget. Karpenter subtracts every node that is already deleting, for any reason, from each budget, so with one shared budget a node or two waiting on their stores used it up and empty nodes stayed. Empty store nodes, which hold no store, may now all be removed at once. Drift replaces up to 10% of the pool's nodes at a time, rounded up to a whole node (one node for pools of up to 10, two for 11 to 20), minus the nodes already deleting or NotReady, which can leave none until a drain finishes. The budgets are the `statefulPool.disruptionBudgets` value of the `karpenter-resources` chart; every budget there names its reasons, since one without reasons limits empty nodes too.

A NodeClaim keeps the expiry and grace period it launched with, so these apply to store nodes launched after an upgrade. Changing either one changes the NodePool's template hash, which marks every existing store node drifted: empty ones are removed and nodes without a blocking store are replaced, each within its budget, while nodes running a store stay until they are replaced for another reason. They still expire at the age they launched with (720h before 1.7.0) and then wait on their stores as before. To move one sooner, delete the store pods on it; the replacement launches with the new settings.

When installed together, Helm releases that create Services wait for the AWS
Load Balancer Controller to become ready. This prevents its admission webhook
from rejecting add-on installation while its pods are still starting.

## Event-driven autoscaling with KEDA

Set `keda_enabled = true` to install KEDA through this add-ons module. KEDA scales application pods; Karpenter supplies nodes. Neither toggle enables the other, and neither creates application scaling triggers automatically. The controller components default to On-Demand EC2 placement to remain available during Spot interruptions.

| Input | Type | Default | Purpose |
|---|---|---|---|
| `keda_enabled` | `bool` | `false` | Install KEDA |
| `keda_namespace` | `string` | `"keda"` | Controller namespace |
| `keda_chart_version` | `string` | `"2.20.2"` | Pinned official chart version |
| `keda_helm_values` | `list(string)` | `[]` | Advanced values overrides, without credentials |

Outputs are `keda_enabled`, `keda_namespace` and `keda_chart_version`; the last two are null when disabled. Install the add-ons before deploying a workload's `ScaledObject`. Configure scaler authentication separately with narrowly scoped access and Secret references; installation grants no AWS data-source permissions. Do not copy credentials into Helm values or trigger metadata.

While a metrics destination other than CloudWatch is on, KEDA's operator also serves its Prometheus metrics on port 8080 and the metrics collector scrapes them into every destination: `keda_scaler_metrics_value` (what each trigger currently reports), `keda_scaler_active`, `keda_scaler_detail_errors_total`, `keda_scaled_object_errors_total`, `keda_scaled_object_paused` and a few more from the curated list in `locals.tf`. They are labelled by namespace, ScaledObject, scaler and trigger index, so a scaling decision can be traced to the trigger that drove it. Only the leader replica runs the scale loops, so the collector discovers every operator pod through a headless `keda-operator-prometheus` Service, which the chart installs through its `extraObjects` value; a `keda_helm_values` document that sets `extraObjects` replaces it, and the scrape then finds no targets.

The chart templates its CRDs, so Helm manages them during upgrades. Remove dependent ScaledObjects and TriggerAuthentications before uninstalling KEDA, and check CRD retention and migration requirements for each version. Do not turn the add-on off while applications depend on it. Only one provider can serve the cluster's `external.metrics.k8s.io` API; check for an existing external-metrics adapter before installing. Control-plane access to KEDA's metrics API and admission webhook must be allowed.

KEDA 2.20's [published test matrix](https://keda.sh/docs/2.20/operate/cluster/) covers Kubernetes 1.33–1.35. Compatibility with Kubernetes 1.36 must be verified in staging; this change does not downgrade a cluster or claim that newer Kubernetes versions have been tested. The configurable chart pin allows a separately verified upgrade.

## Certificates with cert-manager

Set `cert_manager_enabled = true` to install [cert-manager](https://cert-manager.io) through this add-ons module. It issues and renews TLS certificates, for example mutual-TLS certificates from an in-cluster CA. The module installs only the controller, webhook, CA injector and CRDs; Issuers, ClusterIssuers and Certificates belong to the workloads that use them. Every component, including the post-install API check, defaults to On-Demand EC2 placement so renewals continue through Spot interruptions.

| Input | Type | Default | Purpose |
|---|---|---|---|
| `cert_manager_enabled` | `bool` | `false` | Install cert-manager |
| `cert_manager_namespace` | `string` | `"cert-manager"` | Controller namespace |
| `cert_manager_chart_version` | `string` | `"v1.21.2"` | Pinned official chart version |
| `cert_manager_helm_values` | `list(string)` | `[]` | Advanced values overrides, such as webhook replicas, without credentials |

Outputs are `cert_manager_enabled`, `cert_manager_namespace` and `cert_manager_chart_version`; the last two are null when disabled. Install the add-ons before applying Issuers or Certificates.

The chart installs the CRDs with `crds.keep = true`, so turning the add-on off leaves them in place: deleting them would delete every Certificate and Issuer in the cluster and the Secrets they own. Remove those resources yourself before deleting the CRDs. Only one cert-manager can run in a cluster; check for an existing installation before enabling. Control-plane access to the cert-manager webhook must be allowed. Check the pinned version's supported Kubernetes releases before enabling or upgrading.

## EBS storage defaults

With `ebs_csi_driver_enabled`, the local `charts/ebs-storage` release (in `kube-system`) adds two things. Both are on by default.

- **`gp3` StorageClass** (`ebs_default_storage_class_enabled`): encrypted gp3 volumes with `allowVolumeExpansion: true` and `WaitForFirstConsumer` binding, annotated as the cluster default. EKS stopped creating a default class in 1.30. If a class named `gp3` that this release doesn't own already exists, the install fails.
- **Online StatefulSet volume growth** (`statefulset_volume_expansion_enabled`, Kubernetes 1.36+): the API server rejects every change to `spec.volumeClaimTemplates`, so raising a chart's volume size fails the Helm upgrade. The chart fixes this in two parts.
  - A `MutatingAdmissionPolicy` matches StatefulSet updates whose only template change is a larger storage request and whose templates explicitly name the managed `gp3` StorageClass. Other classes (including an implicit default) retain Kubernetes' normal rejection, rather than reporting success when the class may not support expansion. It records the requested sizes in the `ravion.com/volume-claim-template-sizes` annotation and reverts the templates to their stored value. Mutating admission runs before update validation, so the rest of the update is applied. Any other template change still fails as before. `failurePolicy: Ignore` means a policy error also falls back to the API server's rejection, rather than blocking StatefulSet updates.
  - A resizer Deployment (the kubectl image, with a shell copied in from busybox) patches each bound PersistentVolumeClaim of ordinals `start..start+replicas-1` (from `spec.ordinals.start`, defaulting to zero) up to the recorded size every 30 seconds. That includes claims a later scale-up creates at the template's original size. The EBS CSI driver and kubelet expand the volume and filesystem online, so pods are not restarted.

  On clusters older than 1.36, the feature is skipped and a `check` warning is shown. EBS allows one modification per volume every six hours, so a second increase inside that window is applied when the window ends. A Helm upgrade that raised the size and then rolled back leaves the claims at the larger size, because claims can't shrink.

## Interruption queue monitoring

Karpenter's queue gets an `ApproximateAgeOfOldestMessage` CloudWatch alarm by default, independent of workload metrics providers. The default threshold is 60 seconds, using `Maximum` over one 60-second period and `GreaterThanOrEqualToThreshold`. Missing data is non-breaching. Keep the threshold below queue retention (300 seconds by default). This detects stalled consumption; metric publication and notification delays mean it cannot guarantee a response before a Spot interruption.

Set `karpenter_interruption_queue_alarm_actions` and `karpenter_interruption_queue_alarm_ok_actions` to action ARNs for ALARM and OK transitions. Both default to `[]`, so direct notifications require configuration. Standard CloudWatch charges apply. Set `karpenter_interruption_queue_alarm_creation_enabled = false` to opt out; disabling Karpenter also removes the alarm.

## Usage

```hcl
module "eks_addons" {
  source = "git::https://github.com/ravionhq/modules.git//compute/eks/addons?ref=main"

  cluster_name = module.eks.cluster_name
  region       = "us-east-2"

  # Karpenter (default on) needs node placement wiring and cluster access
  cluster_security_group_id = module.eks.cluster_security_group_id
  node_subnet_ids           = module.eks.node_subnet_ids
  ravion_runner_role_arn    = module.eks.ravion_runner_role_arn

  ebs_csi_driver_enabled = true

  # Optional alpha static Spot capacity; zero (the default) removes this pool.
  karpenter_spot_warm_min_instances = 2

  # External Secrets Operator (default on) — narrow the read scope from
  # "everything in this account and region" to one prefix
  eso_secret_and_parameter_arns = ["arn:aws:secretsmanager:us-east-2:111122223333:secret:prod/*"]

  # The default metrics store: Prometheus with its history in S3 through
  # Thanos. Add "amp" for Amazon Managed Prometheus beside it, or instead.
  metrics_providers = ["prometheus"]

  # Workload traces into Tempo in the cluster, its blocks in S3.
  traces_destinations = [{ destination = "tempo" }]
  grafana_enabled     = true

  # Workload logs into an in-cluster Loki backed by S3 in this account.
  logs_providers     = ["loki"]
  log_retention_days = 365

  # Shared public ALB that web workloads bind to via TargetGroupBinding
  public_alb_creation_enabled = true
  public_alb_https_enabled    = true
  public_alb_certificate_arns = [aws_acm_certificate.main.arn]
  public_subnet_ids           = module.network.public_subnet_ids
}
```

> **Pinning a `ref`:** this repository has no `vX.Y.Z` tags. Releases are tagged
> per module definition as `rvn-<definition-type>@<x.y.z>` (for example
> `rvn-aws-network@1.0.1`). Once a release of this stack is cut, pin to
> `?ref=rvn-eks-addons@<x.y.z>`; until then use `?ref=main` or a commit SHA.

## Ravion Operator Terraform names

Every Terraform variable and output previously prefixed with `beacon_` now uses
the equivalent `ravion_operator_` name. Update direct module calls and any
Advanced Terraform variables before upgrading. Ravion form fields already use
the new names, so module instances configured through the form need no input
changes.

Terraform resource labels were renamed as well. Included `moved` blocks preserve
the Secrets Manager and Helm resource addresses; that address rename alone does
not recreate them. The Helm releases are now `ravion-operator` and
`ravion-operator-credential`, the credential `Secret` is `ravion-operator-credential`,
and the Secrets Manager mirror is `ravion/operator/<cluster>/credential`. Upgrading a
cluster installed under the legacy `ravion-beacon` names replaces both Helm releases
and the mirror secret, so expect a short Operator interruption on that apply; the API
credential itself is not reissued. The execution CRD is retained on uninstall and
keeps the old release's Helm ownership annotations, so the Operator release installs
with `take_ownership` to adopt it rather than fail on ownership metadata. The chart comes from
`oci://public.ecr.aws/a8z1i1r2/operator`, and the default connection path is
`/operator/v1/connect`.

### Namespace migration

The default `ravion_operator_namespace` is now **`ravion-operator`**. Shared
observability components follow this default unless their namespace is explicitly
overridden. Moving existing releases from `ravion-beacon` requires Helm release
replacement, including the credential Secret release. The API credential and AWS
Secrets Manager mirror do not need replacement just to change namespaces.

Expect a logs/metrics interruption while the old releases are removed and the new
ones start. Namespace changes **do not migrate PVCs or local data**: inspect and
back up persistent volumes before applying. The existing Loki S3 bucket and AMP
workspace remain unchanged. Review the fresh plan for expected Helm replacements;
a namespace migration is not a no-destroy plan.
Keep `ravion_operator_namespace = "ravion-beacon"` explicitly to defer the move.

### Workload namespace bootstrap

Apply creates missing deployment and observation namespaces before installing
the Operator's namespaced Roles and RoleBindings. For example,
`ravion_operator_deploy_namespaces = ["rvn-app"]` now works on a fresh cluster.
This does not give the Operator namespace-creation permissions.

A separate `ravion-operator-namespaces` Helm release in `kube-system` owns only
namespaces it creates. Existing namespaces are reused without changing ownership.
Created namespaces carry Helm's `keep` policy: removing a namespace from the list,
disabling Operator, or uninstalling add-ons leaves that namespace and its workloads
in place. Namespace deletion remains an explicit administrative operation. Set
`ravion_operator_namespaces_creation_enabled = false` when another stack provisions
all scoped namespaces. Raw Helm values that override scope must be kept in sync
with the Terraform namespace inputs used for bootstrap.

### Shared load balancers

The shared load balancers mirror the ECS Cluster module's pattern: one Terraform-managed ALB (or NLB) is shared by many workloads. A workload module creates its own target group and listener rule, then registers pods with the target group in-cluster via the AWS Load Balancer Controller's [`TargetGroupBinding`](https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/guide/targetgroupbinding/targetgroupbinding/) CRD — enabling any load balancer therefore installs the controller automatically.

Placement and security wiring:

- Public ALB/NLB launch into `public_subnet_ids` (required when either public load balancer is enabled).
- Private ALB/NLB launch into `node_subnet_ids`.
- Each load balancer's security group is granted ingress to `cluster_security_group_id` on all TCP ports, so registered pods are reachable on any container port.

#### Ravion-managed domains

`use_ravion_managed_domains = true` has Ravion issue one wildcard certificate (`*.<leaf>-<hash>.<apex>`) for the cluster and publish a `*.<apex>` ALIAS record to the selected ALB. The certificate becomes the default certificate on that ALB's existing HTTPS listener, and every certificate in `public_alb_certificate_arns` / `private_alb_certificate_arns` stays attached via SNI, so turning the feature on is an in-place certificate swap that never drops TLS for hostnames served off BYO certificates. Workloads then get FQDNs one label under `ravion_cluster_domain_fqdn` without their own certificate or DNS record.

Requirements: exactly one ALB (public or private, not both) with its HTTPS listener enabled, `ravion_aws_account_id` (the Ravion AWS account record), and `module_instance_id` (injected by the runner as `TF_VAR_module_instance_id`). `ravion_cluster_name` overrides the wildcard leaf, which otherwise defaults to the module instance given id and then to `name`.

### Secrets (External Secrets Operator)

Kubernetes has no equivalent of the ECS task definition's `valueFrom` injection, so this add-on installs the [External Secrets Operator](https://external-secrets.io/) as the bridge. Workloads reference a Secrets Manager secret or SSM parameter **by ARN**; the operator reads it with its own Pod Identity credentials and materializes it into a Kubernetes Secret in the workload's namespace. Secret values never pass through Terraform state, Helm values, or Helm release history.

**Contract for workload charts.** The stores are cluster-scoped, so a chart in any namespace references them by name with no per-namespace setup:

| Backend | `secretStoreRef.name` | `secretStoreRef.kind` | `apiVersion` |
|---|---|---|---|
| AWS Secrets Manager | `ravion-aws` (`eso_secrets_manager_store_name`) | `ClusterSecretStore` | `external-secrets.io/v1` |
| AWS SSM Parameter Store | `ravion-aws-parameter-store` (`eso_parameter_store_store_name`) | `ClusterSecretStore` | `external-secrets.io/v1` |

There are two stores because ESO's AWS provider takes a single `service` per store — Secrets Manager and Parameter Store cannot share one. `ravion-aws` is the Secrets Manager store, which is the name Ravion app charts default to; charts select the Parameter Store variant only for `ssm` references. Both names are outputs (`eso_secrets_manager_store_name`, `eso_parameter_store_store_name`), so charts should read them rather than hardcode.

A workload's `ExternalSecret` then looks like:

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: my-service
spec:
  secretStoreRef:
    name: ravion-aws
    kind: ClusterSecretStore
  target:
    name: my-service-env
  data:
    - secretKey: DATABASE_URL
      remoteRef:
        key: arn:aws:secretsmanager:us-east-2:111122223333:secret:prod/db-AbCdEf
        property: password # optional JSON-key extraction, ECS `::jsonkey::` parity
```

**IAM scoping.** The operator's Pod Identity role grants `secretsmanager:GetSecretValue`, `secretsmanager:DescribeSecret`, `ssm:GetParameter`, and `ssm:GetParameters`. Because workload secrets are created long after this stack applies, the default resource scope is every secret and parameter **in this account and region**. Set `eso_secret_and_parameter_arns` to narrow it to specific ARNs or prefixes — or to reach other regions and accounts, which the default deliberately excludes. The `ClusterSecretStore`s themselves carry a namespace condition: by default only the Ravion Operator's workload namespaces may reference them, and `eso_allowed_namespaces` overrides that list. The plan fails rather than create unconditioned stores when that list would be empty (Operator disabled or in full-cluster mode with no explicit namespaces), because an open store plus the account-wide read role would let any pod-creating principal read any secret. Secrets encrypted with a customer-managed KMS key additionally need that key listed in `eso_kms_key_arns`; the AWS-managed `aws/secretsmanager` and `aws/ssm` keys need no explicit grant.

**At rest.** The values themselves live only in AWS Secrets Manager / Parameter Store, encrypted with KMS there. The Kubernetes Secrets the operator materializes are stored in etcd under **KMS envelope encryption**, which the [`compute/eks`](..) cluster module enables by default (`secrets_encryption_enabled`, `true`, creating a dedicated CMK per cluster unless `secrets_kms_key_arn` is supplied). Materialized Secrets are still readable by anything with Secret read RBAC in that namespace; mounting values as files via the [AWS Secrets Store CSI driver](https://github.com/aws/secrets-store-csi-driver-provider-aws), which skips the Kubernetes Secret object entirely, is a future hardening option not implemented here.

### Logs, metrics and traces providers

Each signal is a list of destinations. **Loki, Prometheus with Thanos, and Tempo, each storing in S3, are the defaults**, so a cluster that touches nothing renders both dashboard tabs and has its traces in the in-cluster Grafana; nothing CloudWatch is installed by default or as a side effect of anything else. Add as many destinations as you like per signal — the collectors fan out, so a log file is tailed once and the cluster scraped once however many copies leave it.

| `logs_providers` | Collector | Destination | In Ravion |
|---|---|---|---|
| `loki` *(default)* | Alloy DaemonSet | In-cluster Loki, chunks in an S3 bucket in your account | **Renders**, through Ravion Operator |
| `cloudwatch` | OpenTelemetry DaemonSet (`awscloudwatchlogs`) | Log group `/ravion/eks/<cluster>`, one stream per pod as `<namespace>/<pod>/<container>` | **Renders**, and is the fallback when the in-cluster agent is offline |
| `grafana_cloud` | Alloy (`loki.write` with basic auth) | Your Grafana Cloud Loki endpoint | Ships + "Open in Grafana Cloud" |
| `datadog` | OpenTelemetry (`datadog`) | Datadog intake for the chosen site | Ships + "Open in Datadog" |
| `new_relic` | OpenTelemetry (`otlp_http`) | New Relic OTLP, US or EU | Ships + "Open in New Relic" |
| `opensearch` | OpenTelemetry (`opensearch`, SigV4) | An Amazon OpenSearch Service domain | Ships + "Open Dashboards" |
| `splunk` | OpenTelemetry (`splunk_hec`) | Splunk HTTP Event Collector | Ships |
| `otlp` | OpenTelemetry (`otlp_http`) | Any OTLP/HTTP receiver | Ships |

| `metrics_providers` | Exporter | Destination | In Ravion |
|---|---|---|---|
| `prometheus` *(default)* | `prometheusremotewrite` | Prometheus in your cluster on its own volume; Thanos keeps its history in S3 | **Renders**, through Ravion Operator, behind AMP when both are selected |
| `mimir` | `prometheusremotewrite` | Grafana Mimir in your cluster, three copies of every sample, history in S3 | **Renders**, through Ravion Operator, after Prometheus when both are selected |
| `amp` | `prometheusremotewrite` + SigV4 | Amazon Managed Prometheus workspace in your account | **Renders**, first when selected |
| `cloudwatch` | the CloudWatch agent (add-on) | `ContainerInsights` metric namespace | **Renders**, last in the chain |
| `grafana_cloud` | `prometheusremotewrite` + basic auth | Grafana Cloud Prometheus remote write | Ships + link |
| `datadog` | `datadog` | Datadog intake | Ships + link |
| `new_relic` | `otlp_http` | New Relic OTLP | Ships + link |
| `otlp` | `otlp_http` | Any OTLP/HTTP receiver | Ships |

**Several rendering providers are a fallback chain, never a merge.** `logs_rendering_providers` and `metrics_rendering_providers` publish the selected members of a fixed order — logs `loki → cloudwatch`, metrics `amp → prometheus → cloudwatch` — and the dashboard reads the first store that can answer right now, saying which one it is showing. That turns the in-cluster store's one weakness (no agent, no logs) into a soft failure rather than an empty tab. Merging two stores for the same workload would show every line twice, so it is deliberately not done.

**Cost is a choice the form makes visible.** The in-cluster store costs S3 storage and requests plus the collector pods, with no per-gigabyte ingest. AMP bills per sample (roughly $25–50/month for a 20-service cluster). CloudWatch Logs bills per gigabyte ingested and then stored; Container Insights bills per metric. Every vendor bills for what it receives, so two ship-only destinations is two bills for the same lines — by selection, never by accident.

**Vendor credentials never pass through Ravion.** Every key is a Secrets Manager ARN. The External Secrets Operator this module installs reads it with its own Pod Identity role and materializes a Kubernetes Secret in the collector namespace; the collectors read it as an environment variable, and the value appears in no Helm value, no Terraform output, and no release history. Selecting a vendor with `eso_enabled = false` fails the plan rather than installing a collector that cannot authenticate.

**Amazon OpenSearch Service authenticates with an IAM role, not a key.** The collector signs its requests with its Pod Identity role, published as `logs_opensearch_role_arn`; the domain's own access policy or fine-grained role mapping has to name that role, and this module cannot write it because it does not manage the domain. The IAM half it does write is scoped to `es:ESHttp*` on the account's domains in this region.

**In-cluster Prometheus is a store, not a scraper.** Every scrape in this module belongs to the one collector, which owns the curated allow-list and the label contract; the Prometheus this provider installs runs with `web.enable-remote-write-receiver`, no scrape jobs, no alertmanager, no pushgateway and no second copy of the exporters already running. It keeps recent data on its own volume, and a Thanos sidecar uploads each two-hour block to S3. `prometheus_remote_write_endpoint` is where samples are written; `prometheus_endpoint` is Thanos Query, which answers over the sidecar's recent data and the Store Gateway's history, and is what Grafana and Ravion Operator read. Like Loki, it has no ingress: every Service is ClusterIP, and Ravion reads it through Ravion Operator, whose allowlist this module writes.

`metrics_prometheus` sets local retention (15 days), the volume size (50Gi) and its StorageClass (the managed encrypted `gp3`, or the cluster default when the EBS CSI driver is off, in which case another provisioner must supply one), S3 retention (365 days), and an existing dedicated bucket. `s3_storage_enabled = false` keeps Prometheus on its own volume only. `endpoint` points at a Prometheus you already run and skips **every** managed Prometheus, Thanos, IAM and bucket resource; it must accept both writes and queries.

Thanos runs Query, Store Gateway and a **single** Compactor. Only the Compactor deletes metrics objects: it owns retention at every resolution (raw, 5m, 1h), and no bucket expiration rule competes with it. Its 20Gi working volume, which removing Thanos deletes with it, and every component's resources and placement, are set through `thanos_helm_values`; compaction space and memory need tuning as data grows. S3 does not replace Prometheus's volume: blocks upload every two hours, so losing the volume can lose recent samples. The single-replica defaults are **not highly available**, and S3 requests and storage, EBS volumes and pod capacity are all billed.

**Which collector runs.** Alloy carries the loki-family destinations (`loki`, `grafana_cloud`) because Ravion's log views are written against its label contract; the OpenTelemetry contrib DaemonSet carries the rest. A default cluster runs Alloy alone; a CloudWatch-only cluster runs the OpenTelemetry collector alone; a cluster with both runs both, each reading the same files once. `logs_excluded_namespaces` (default `kube-system`, `kube-node-lease`, `amazon-cloudwatch`, `ravion-operator`, `ravion-beacon`) keeps a namespace out of both, including the legacy namespace during migration.

**Migration from 0.7.x.** `logs_enabled`, `metrics_enabled` and `cloudwatch_observability_enabled` were read as fallbacks in 0.8.0 and 0.8.1, and are **removed in 0.8.2** — an instance still on 0.7.x should pass through 0.8.1, which maps them onto the lists:

| Before | After the upgrade |
|---|---|
| `logs_enabled = true` | `logs_providers = ["loki"]` — same pipeline, same bucket, same endpoint |
| `logs_enabled = false` | `logs_providers = []` — stays off; it does not adopt the new default |
| `metrics_enabled = true` | `metrics_providers = ["amp"]` |
| `cloudwatch_observability_enabled = true` | `cloudwatch` appended to `metrics_providers`, so `[amp, cloudwatch]`: AMP renders, Container Insights is the fallback |

The one behavioural change on upgrade is that the CloudWatch add-on is re-applied with **Auto-Monitor off**, so agents previously injected into workloads leave them on their next rollout. Anyone who actually wanted Application Signals turns its toggle on.

### Workload metrics (Amazon Managed Prometheus)

`amp` in `metrics_providers` turns on a Prometheus pipeline that lives entirely in the customer's account: an [Amazon Managed Prometheus](https://docs.aws.amazon.com/prometheus/latest/userguide/what-is-Amazon-Managed-Service-Prometheus.html) workspace, `kube-state-metrics`, and a single-replica OpenTelemetry collector running the [AWS Distro for OpenTelemetry](https://aws-otel.github.io/) image. The collector scrapes three targets (four with KEDA installed), drops everything outside a curated allow-list, and remote-writes the rest to the workspace signed with SigV4.

| Target | Reached via | What it contributes |
|---|---|---|
| cAdvisor (`/metrics/cadvisor`) | kubelet, through the **API server proxy** (`/api/v1/nodes/<node>/proxy/...`) | Per-container CPU, throttling, memory, network, OOM kills |
| `kube-state-metrics` | in-cluster Service | Desired vs. actual replicas, pod phase, restart and termination reasons, HPA state, node conditions, capacity and cordoning, volume claims and volumes with their phase and size |
| kubelet `/metrics/resource` | kubelet, through the API server proxy | Node CPU and memory headline numbers |
| KEDA operator (`:8080/metrics`), only with `keda_enabled` | every operator replica, discovered by DNS through a headless Service | Each scaler trigger's current value (`keda_scaler_metrics_value`), active state and errors, ScaledObject errors and pauses, and scale-loop latency |

Scraping through the API server proxy rather than each node's port 10250 is what makes this work on private-endpoint clusters and behind restrictive node security groups: the collector needs a network path to the Kubernetes API and nothing else. The cost is `nodes/proxy` in its ClusterRole, which is the only permission beyond reading the node list.

There is deliberately **no node-exporter**: node capacity comes from `kube_node_status_capacity` and node usage from the kubelet, which covers the curated set without a DaemonSet on every node.

**The allow-list is the design.** AMP bills per sample ingested, and an unfiltered Kubernetes cluster produces tens of thousands of series. The collector keeps ~8 cAdvisor families, ~24 kube-state families, and 2 kubelet families — roughly 75 series per pod — with a `keep` action in `metric_relabel_configs`, which runs *before* samples enter collector memory. cAdvisor's `id`, `name` and `image` labels are dropped (they change on every restart and nobody queries them), and cAdvisor's pod-level aggregate rows — the ones with an empty `container` label — are dropped for the CPU, memory and OOM families, but **kept** for the network families, which only exist on those rows.

The base list lives in `locals.tf`. Widen it with `metrics_additional_allowlist`, whose entries are appended to every scrape job:

```hcl
metrics_providers            = ["amp"]
metrics_additional_allowlist = ["my_app_requests_total", "my_app_.*_seconds"]
```

Prometheus anchors relabel regexes at both ends, so each entry must match a **whole** metric name: `my_app_.*`, never `.*my_app.*`.

**Cost levers, in order of effect:** `scrape_interval_seconds` (default `60`; sample count scales inversely), the allow-list, and the number of pods. Expect roughly $25–50/month for a 20-service cluster and $150–250/month for 100 services with the curated set.

**The workspace.** One per cluster, aliased `ravion-<cluster_name>`. Set `amp_workspace_id` to bring an existing one instead — for sharing a workspace across clusters, or for reaching one that already exists. `amp_region` puts the workspace (or points remote write at one) in a different region than the cluster, which is the answer for regions where AMP is not offered: remote write works cross-region, at the cost of inter-region data transfer. AMP's regional availability is not validated by this module, because a static region list rots faster than it helps.

**Identity.** The collector's service account is bound by EKS Pod Identity to a role whose only permission is `aps:RemoteWrite` on that single workspace ARN. The `sigv4auth` extension configures no credentials of its own — it signs with whatever the AWS SDK default credential chain resolves, which the Pod Identity Agent populates.

**Namespace.** The metrics components share Ravion Operator's namespace (`ravion_operator_namespace`, default `ravion-operator`), so Ravion's in-cluster components live in one place. `metrics_namespace` splits them if that is not wanted.

**Sizing.** One collector Deployment scrapes every node, which is comfortable to roughly 100 nodes at a 60-second interval. Past that, the escape hatch is the chart's target allocator with a StatefulSet — deliberately not in this release. `otel_collector_resources` defaults to requests of `100m` / `256Mi` and a memory limit of `512Mi`; the limit matters because the collector's `memory_limiter` processor sizes itself as a percentage of the container limit, and with no limit it would measure against the whole node.

### Workload logs (Loki on S3)

`loki` in `logs_providers` (the default) turns on a log pipeline that lives entirely in the customer's account: [Grafana Alloy](https://grafana.com/docs/alloy/latest/) as a DaemonSet reading every container's stdout off its own node, [Loki](https://grafana.com/docs/loki/latest/) in the cluster indexing and serving it, and an S3 bucket holding every chunk.

**Loki is never exposed.** No ingress, no load balancer, not even the chart's nginx gateway — a ClusterIP Service on port 3100 and nothing else. Ravion reads it by asking the Ravion Operator to proxy a query over the WebSocket Ravion Operator already holds, so there is no inbound path to open, nothing to put a certificate on, and no log data leaving the account except as the answer to a query. That is also why `loki_endpoint` is an in-cluster URL: it is what Ravion Operator's proxy allowlist names, not something to publish.

#### The label set is a contract

Loki indexes labels and stores everything else. A label with many distinct values multiplies streams, and streams are what a Loki runs out of — so the collector attaches exactly three, all of them low-cardinality:

| Label | Source | Why it is safe to index |
|---|---|---|
| `namespace` | the pod's namespace | Bounded by the cluster |
| `app` | `app.kubernetes.io/name`, falling back to `app`, falling back to `workload` | One value per application |
| `workload` | the pod's controller with the ReplicaSet hash stripped | Stable across rollouts |

Severity (`level`) and the pod name (`pod`) are attached as **structured metadata**, not labels: they are stored and filterable per line but not indexed, so neither splits one request's lines across several streams. There is deliberately **no pod-name label** — that would turn one stream per workload into one per replica per restart — and Alloy explicitly drops the `filename` label that `loki.source.file` adds, because the path contains the pod UID and would smuggle the same cardinality back in. The pod name in structured metadata is what lets the workload log view show one replica at a time.

**Operator deploy logs.** Ravion Operator runs each in-cluster deploy in an executor Job whose stdout is that deploy's log. Those pods live in the Operator namespace, which `logs_excluded_namespaces` keeps out of the store, so the exclusion is gated on the `operator.ravion.dev/module-deployment` label the Operator puts on executor pods: they are collected, every other pod in an excluded namespace is not, and their lines carry the module deployment id as the `ravion_module_deployment` label. One deploy is one stream, bounded by deploys rather than replicas, and the Ravion deploy page reads it back through Ravion Operator like any other workload log.

**Changing these names is a breaking change** for Ravion's log views, which build LogQL selectors on them. `tests/logs.tftest.hcl` asserts the whole set for exactly that reason.

#### Retention

Two mechanisms, and they are not redundant:

- **Loki's compactor is the authority.** `log_retention_days` becomes `limits_config.retention_period`, and the compactor (`retention_enabled: true`, which is *off* in stock Loki and the single most common reason a Loki bucket grows forever) rewrites the index and deletes expired chunks. This is why Loki's IAM role carries `s3:DeleteObject`.
- **The bucket lifecycle rule is the backstop**, and expires objects **seven days later** than the compactor would. The gap is deliberate: a rule that expired on the same day could delete an index file the compactor still intends to read. It only ever sweeps up what a compactor that stopped running would have orphaned.

`loki_s3_bucket_name` brings an existing bucket instead, and the module then manages neither it nor its retention — only the compactor half applies.

#### Sizing and storage

Loki runs in **single-binary mode**: every target in one StatefulSet replica, with the memcached chunk and result caches, the gateway, the canary and the bundled MinIO all off. A simple-scalable deployment is three workloads plus two memcached tiers before it stores a byte, which is the wrong shape for a cluster running twenty services. `loki_helm_values` is the documented escape hatch for larger ones.

`loki_persistence_enabled` defaults to **on whenever the module's gp3 StorageClass exists** (`ebs_csi_driver_enabled`), and off otherwise, since a PVC with no StorageClass never binds. Loki's chunks are in S3 either way; what the local volume holds is the write-ahead log, the compactor's working directory, and the index cache, so with a volume a restart loses no logs. With persistence off the module mounts an `emptyDir` at `/var/loki` sized by `loki_persistence_size` — necessary, not cosmetic, because the chart only mounts that path when persistence is on and the container runs with a read-only root filesystem.

A StatefulSet's volume layout cannot change in place, so switching an existing Loki between the two runs a small `loki-volume-migration` release first: its Job asks Loki to flush to S3, then deletes the Loki StatefulSet together with its pod, and the Loki release recreates both with the new layout in the same apply. Loki is down for about a minute, from the delete until the new pod is ready; Alloy retries in the meantime. The pod is never orphaned: a recreated StatefulSet that adopts a pod without its volume cannot add the volume in place and never replaces the pod, which is what version 0.1.0 of the migration chart did. On a cluster it left that way, the Job replaces the pod on the next apply. When the layout already matches, the Job changes nothing.

#### CloudWatch is a provider, not a mode

Container Insights used to be a section of its own, defaulting to off and described as a legacy toggle. It is now `cloudwatch` in `logs_providers` and `metrics_providers`, and the add-on is installed because one of those lists names it — never as a default and never as a side effect.

Its two halves follow the two lists. `cloudwatch` in `metrics_providers` runs the CloudWatch agent (Container Insights, `cloudwatch_enhanced_observability_enabled` on by default); `cloudwatch` in `logs_providers` turns on the add-on's Fluent Bit half, which writes to `/aws/containerinsights/<cluster>/application`. Ravion's own CloudWatch log pipeline is separate and writes to `/ravion/eks/<cluster>` through the OpenTelemetry collector, with one stream per pod named `<namespace>/<pod>/<container>` — that is the group `logs_cloudwatch_log_group` publishes and the service modules query.

**Auto-Monitor is pinned off.** The add-on's admission webhook, left at its default, injects the AWS Distro for OpenTelemetry agent into *every* workload in the cluster and restarts the pods to do it — which is where a wall of `AWS Application Signals…` log noise comes from on a cluster that only asked for metrics. The module always sends `manager.applicationSignals.autoMonitor.monitorAllServices = false` unless `cloudwatch_application_signals_enabled` is set.

Application Signals with **no namespace list** is a deliberate whole-cluster opt-in and flips that switch to `true`. Application Signals **with** a namespace list keeps the cluster-wide switch off and publishes the namespaces as `cloudwatch_application_signals_namespaces`: annotate exactly those namespaces for auto-instrumentation (`instrumentation.opentelemetry.io/inject-<language>: "true"`, per the AWS Application Signals documentation for the language in use). The module does not annotate them itself, because that would mean taking Helm ownership of namespaces it did not create.

`metrics_cloudwatch.addon_configuration_values` is merged over the module's document per top-level key, for anything the add-on supports that this module does not surface.

The cluster module's Logs tab keeps the EKS control-plane group (`/aws/eks/<cluster>/cluster`), which is native to EKS and unaffected.

### Workload traces (OTLP collector and Tempo)

A non-empty `traces_destinations` runs an OpenTelemetry collector of its own, `ravion-otel-otlp`, apart from the one that scrapes the cluster, so a burst of spans never competes with the scrape. It receives OTLP over gRPC (4317) and HTTP (4318) at an in-cluster Service, adds the sending pod's namespace, pod and workload to every span, batches, and sends each trace to every destination with retries. Its queue is in memory: a restart, or retries that run out, can lose pending spans. While metrics are on it also takes workload OTLP metrics into the metrics destinations, without the scrape allow-list, so every series a workload sends is billed. While Loki is a logs provider it also takes OTLP logs into Loki through Loki's native OTLP endpoint (`/otlp/v1/logs`). This is for logs a sender exports itself, such as ones relayed for machines outside the cluster; pod stdout still comes through Alloy. A resource's `service.name` becomes the `service_name` label, and its other attributes are kept as structured metadata. Without Loki the collector has no logs pipeline and answers `/v1/logs` with 404.

Applications need OpenTelemetry SDKs or separately configured auto-instrumentation: this module injects no agents and restarts no pods, and sampling stays the application's. For OTLP/HTTP, point the SDK at the `otlp_http_endpoint` output:

```text
OTEL_SERVICE_NAME=my-service
OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
OTEL_EXPORTER_OTLP_ENDPOINT=http://ravion-otel-otlp.ravion-operator.svc.cluster.local:4318
```

That is a base URL: `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` takes it with `/v1/traces` appended. For gRPC, use `otlp_grpc_endpoint` with protocol `grpc`. The receiver authenticates no sender: any pod that reaches its Service can send spans under any service name. Restrict who reaches it with a NetworkPolicy where not every workload in the cluster is trusted with the trace data.

`{ destination = "tempo" }` installs Tempo in monolithic mode from the grafana-community chart. Its settings, all optional:

- `storage_backend`: `s3` (the default), a dedicated private encrypted bucket created for it, or `s3_bucket_name`, read and written through Tempo's own Pod Identity role; or `local`, Tempo's own volume, with no AWS access, for a single replica.
- `retention_days` (30), enforced by Tempo's compactor.
- `persistence_enabled`, `persistence_size` (10Gi) and `storage_class`: a PersistentVolumeClaim for the write-ahead log, the live store and, with `local`, the blocks, so spans not yet in a block survive a restart. On by default with the module's `gp3` class; off, a size-limited scratch volume that restarts empty.
- `metrics_generator_enabled`: service graphs and span metrics, written to the in-cluster Prometheus or, without it, AMP, for the service map in Grafana's Tempo data source.
- `chart_version` and `helm_values`, any other chart value as an object, merged over the module's own, then `tempo_helm_values`.

`tempo_endpoint` is Tempo's query API for a Grafana Tempo data source; with `grafana_enabled`, the module's Grafana has one already. There is no Ravion trace tab, and every Tempo Service is ClusterIP.

`{ destination = "xray" }` writes to AWS X-Ray in `region` (the cluster's when null) through the collector's own Pod Identity role. `grafana_cloud`, `datadog`, `new_relic` and `otlp` take the same site and Secrets Manager ARN fields as their logs and metrics counterparts, and a vendor that is also a logs or metrics destination uses that signal's site and credential.

### S3 buckets and upgrading to 0.15

Existing metrics and trace buckets must be dedicated to this cluster, in its region, and allow the generated roles. The module changes neither their encryption nor their lifecycle and grants no customer-managed KMS access. Buckets the module creates are not versioned and are force-destroyable: removing their destination, turning off `metrics_prometheus.s3_storage_enabled` or Tempo's S3 storage, or destroying the stack deletes the bucket **and its history**. Existing buckets are never deleted. Export what you need first.

**Upgrading to 0.15** changes the defaults: metrics go to Prometheus with Thanos instead of AMP, traces go to Tempo, and the EBS CSI driver is on. Explicit selections are kept. To keep a managed AMP workspace, keep `amp` in `metrics_providers`, alone or beside `prometheus`: removing it destroys the workspace and its history, which is not copied to S3. An existing in-cluster Prometheus keeps its release and volume, gets a Thanos sidecar, and its published query URL becomes Thanos Query; blocks it compacted before are not uploaded. Namespace moves still do not migrate volumes. Set `traces_destinations = []` to defer traces, and set `ebs_csi_driver_enabled` explicitly where another stack owns the add-on.

### Grafana

There are two Grafana stories here, and which one applies depends on whether you want to see the logs.

**Metrics only → Amazon Managed Grafana** (`grafana_role_creation_enabled`). AMG can query AMP perfectly well. The toggle creates an IAM role trusted by `grafana.amazonaws.com` with an `aws:SourceAccount` condition (this account by default, `grafana_source_account_id` to point at another) — the confused-deputy guard AWS documents for service principals. No Grafana workspace is created: provisioning one requires IAM Identity Center or SAML wiring that is organization-scoped, and putting an org-level blast radius behind a cluster-level toggle is the wrong trade.

In the workspace's *Data sources* page, add a Prometheus source with SigV4 auth:

```
Type:        Prometheus
URL:         https://aps-workspaces.<region>.amazonaws.com/workspaces/<amp_workspace_id>
SigV4 auth:  enabled
Region:      <amp_region>
Assume role: <grafana_role_arn>
```

**Metrics, logs and traces → in-cluster Grafana** (`grafana_enabled`). AMG runs in an AWS-managed VPC and cannot reach a ClusterIP Service, so "the logs, in Grafana" is only answerable by a Grafana inside the cluster. The release is preprovisioned with a datasource per selected store — Loki, Prometheus through Thanos Query, and Tempo over plain in-cluster HTTP, and AMP over SigV4, signed with credentials the Pod Identity Agent supplies to its own role — and a datasource whose pipeline is not installed is simply not rendered.

By default there is no ingress and no Service type beyond ClusterIP. Reach it with:

```console
kubectl -n <grafana_namespace> port-forward svc/<grafana_service> 3000:80
```

Grafana loads dashboards from ConfigMaps in its own namespace labelled `grafana_dashboard: "1"` (into the folder a `grafana_folder` annotation names), and alert rules, contact points and policies from ConfigMaps labelled `grafana_alert: "1"`, such as an EKS Helm chart module installs. It rescans dashboards itself; alerting is read when it starts, so restart Grafana to pick up an alerting change. Its sidecars' role stays inside that namespace. Users, teams, service accounts and alert state live in Grafana's SQLite database, which the module keeps on a 2Gi gp3 volume (Grafana runs as a StatefulSet) whenever the managed gp3 class exists. `grafana_resources` sizes it (100m / 256Mi, limit 512Mi); raise the memory for many dashboards or alert rules.

The chart generates an admin password into a Secret; `grafana_helm_values` is the route to an existing admin secret, plugins or a different volume. A module that quietly published a Grafana with a default password to the internet would be a bug, not a convenience.

**Access** (`grafana_access`) serves Grafana over HTTPS at `hostname`, through one of two methods. Either way Grafana stays a ClusterIP Service, its `root_url` is `https://<hostname>`, the URL OAuth providers redirect back to, and plan refuses access without a hostname. DNS is not managed.

- `method = "load_balancer"` (the default): the chosen shared ALB reaches Grafana's pods through an IP target group, a host-header rule on the HTTPS listener, and a TargetGroupBinding the load balancer controller keeps registered. `load_balancer = "private"` (the default) uses the internal ALB, reachable only from the VPC and networks connected to it, such as a VPN or a Tailscale subnet router; its security group admits `private_alb_ingress_cidr_blocks`, which by default covers the private ranges a subnet router's traffic arrives from. `"public"` uses the internet-facing ALB, so anyone can reach the sign-in page. Plan refuses it without the chosen ALB's HTTPS listener. Point the hostname at `private_alb_dns_name` or `public_alb_dns_name`; a public record works for the private ALB too, since it resolves to private addresses only reachable from inside.
- `method = "ingress"`: the Grafana chart's own Ingress routes `hostname` to the Service and asks for TLS for it, served by the controller of `ingress_class_name` (the cluster's default IngressClass when null), with `ingress_annotations` and `ingress_tls_secret_name` passed to it as they are. With the [Tailscale Kubernetes operator](https://tailscale.com/kb/1439/kubernetes-operator-cluster-ingress)'s `tailscale` class and a `<name>.<tailnet>.ts.net` hostname, Grafana becomes one device on the tailnet named `<name>`, with a Let's Encrypt certificate, and nothing else in the VPC is reachable through it. The tailnet needs MagicDNS and HTTPS certificates turned on. Install the class's controller before turning this on: with any shared load balancer, the AWS Load Balancer Controller runs too, and its admission webhook refuses an Ingress whose IngressClass does not exist yet (`invalid ingress class: IngressClass.networking.k8s.io "tailscale" not found`).

**Sign-in** (`grafana_auth_providers`, `grafana_default_role`) is Grafana's own, under Grafana's own setting names. `grafana_auth_providers` lists every way to sign in, one entry each, and plan refuses an empty list:

- `basic` (the default, `[{ provider = "basic" }]`) is username and password for Grafana's local users, including the generated admin, and takes no other field. Without it, the login form and HTTP basic auth are both off, so a password works nowhere.
- Any of Grafana's OAuth providers side by side: `google`, `github`, `gitlab`, `azuread` (Microsoft Entra ID), `okta` and `generic_oauth` (Keycloak, Auth0, Authentik or any OpenID Connect provider). Each entry becomes Grafana's `[auth.<provider>]` section. In the form, each one is a card edited in its own dialog.
  - Typed fields cover what each provider needs: allowed domains, groups, organizations or team IDs, role mapping (`role_attribute_path`), and the tenant, org URL, self-managed URL or endpoints.
  - `settings` passes any other key of the section through verbatim.
  - `grafana_default_role` (`Viewer`, `Editor` or `Admin`; default `Viewer`) is the role an account gets the first time it signs in through one, unless its role mapping says otherwise.
- Every client secret is a Secrets Manager ARN. The External Secrets Operator writes it into a Secret, and Grafana reads it as `GF_AUTH_<PROVIDER>_CLIENT_SECRET`, never as a Helm value.
- Grafana takes environment variables as an EKS workload does. `grafana_environment_variables` is plain `{ name, value }` objects, and `grafana_secrets` is `{ name, value_from }` references, each a full Secrets Manager or SSM Parameter Store ARN. A Secrets Manager ARN may end in ECS's `:<json key>:<version stage>:<version id>` to read one key of a JSON secret, as in `arn:aws:secretsmanager:us-east-2:111122223333:secret:prod/app-AbCdEf:GRAFANA_CLIENT_SECRET::`. The External Secrets Operator reads every reference inside the cluster, so none is a Helm value.
  - Grafana reads any setting from `GF_<SECTION>_<KEY>`, so `GF_AUTH_<PROVIDER>_CLIENT_ID` and `GF_AUTH_<PROVIDER>_CLIENT_SECRET` in `grafana_secrets` give a provider its client, in place of `client_id` and `client_secret_arn`.
  - Grafana expands `$__env{NAME}` in every setting, so a role mapping can name a group from an environment variable: `contains(groups[*], '$__env{ADMINS_GROUP}') && 'Admin' || 'Viewer'`.
- Roles can follow groups at every sign-in through `role_attribute_path`. For Google Workspace groups, Grafana reads a user's direct group memberships, as group emails, only when `scopes` includes `https://www.googleapis.com/auth/cloud-identity.groups.readonly`, and the Cloud Identity API is enabled in the OAuth client's Google Cloud project. For example, `scopes = "openid email profile https://www.googleapis.com/auth/cloud-identity.groups.readonly"` with `role_attribute_path = "contains(groups[*], 'grafana-admins@example.com') && 'Admin' || 'Viewer'"`.
- Plan refuses these configurations:
  - No way to sign in at all.
  - A provider without its client ID and secret ARN, or without its tenant, org URL or endpoints.
  - A client secret placed in `settings`.
  - Google using Workspace groups, in `allowed_groups` or `role_attribute_path`, without the Cloud Identity groups scope.
  - Google, GitHub or gitlab.com with no restriction, since anyone with an account there could otherwise sign in.
- Register `https://<hostname>/login/<provider>` as each OAuth application's redirect URI.

**Self-hosted Grafana elsewhere** can reach AMP the same way AMG does, given credentials that can assume `grafana_role_arn`:

```yaml
apiVersion: 1
datasources:
  - name: ravion-amp
    type: prometheus
    access: proxy
    url: https://aps-workspaces.<region>.amazonaws.com/workspaces/<amp_workspace_id>
    jsonData:
      httpMethod: POST
      sigV4Auth: true
      sigV4AuthType: default
      sigV4Region: <amp_region>
      sigV4AssumeRoleArn: <grafana_role_arn>
```

It cannot reach Loki unless it runs in the cluster. Note that SigV4 also requires `sigv4_auth_enabled = true` under `[auth]` in `grafana.ini` — the in-cluster release sets that for you, and a datasource that asks for SigV4 without it fails to authenticate with no hint as to why.

Values for every snippet come from module outputs: `amp_query_endpoint`, `amp_region`, `amp_workspace_id`, `grafana_role_arn`, `loki_endpoint`, `grafana_namespace`, `grafana_service`.

### Ravion Operator

Ravion Operator is Ravion's in-cluster agent. It dials the control plane **outbound** over a single WebSocket — the control plane can never dial in, because a private-endpoint EKS API is reachable from nowhere else — and reports workload state. Optionally, and separately, it can perform Ravion's Helm deploys from inside the cluster.

Off by default. `ravion_operator_enabled = true` does three things in one apply:

1. **Mints** the cluster's credential with the `ravion` provider (`ravion_operator_credential`). Ravion issues a client secret on the organization's shared WorkOS M2M application server-side, records it against this cluster's Ravion Operator row, and returns a `client_id` + `client_secret` pair.
2. **Stores** that pair — in a Kubernetes `Secret` named `ravion-operator-credential` in `ravion_operator_namespace` under the keys `clientId` and `clientSecret`, and, as a mirror, in an AWS Secrets Manager secret in *your* account (`ravion/operator/<cluster>/credential`) carrying the same two keys.
3. **Installs** the agent chart, wired to that Secret.

```hcl
module "eks_addons" {
  # ...
  ravion_operator_enabled = true

  # Optional: bound what the agent can see to the namespaces Ravion deploys into
  ravion_operator_namespace_scope = ["app-prod", "app-stg"]
}
```

There is **no API-token input**. The `ravion` provider authenticates with `RAVION_BASE_URL` + `RAVION_API_KEY`, which a Ravion pipeline injects into the run automatically; the organization the cluster is attached to comes from the key's claims, so a key for one organization can never attach a cluster to another. Applying this module **outside** a Ravion pipeline means exporting both yourself — see [Applying outside a Ravion pipeline](#applying-outside-a-ravion-pipeline).

#### The credential, and the mirror

The client secret is minted by WorkOS and returned **exactly once**. Ravion keeps no plaintext copy, so `ravion_operator_credential` has no refresh (its `Read` is a state passthrough) and cannot be imported. **Terraform state holds the credential.**

The Secrets Manager secret is the operator's **recovery copy of what state holds** — a mirror, deliberately not an idempotency anchor. Nothing reads it back, and the module no longer asks it "has this cluster been enrolled already?"; that question belonged to the curl-era enrollment and is gone. Every argument of the resource is `RequiresReplace`, and **a create for a cluster ARN that already has an agent mints a new secret and revokes the previous one** — so there is no `409`, no destroy-first dance, and a half-failed apply is simply retryable. Rotation is `tofu apply -replace=…`; a lost state is recovered the same way, at the cost of one reconnect.

The runner needs, alongside the existing AWS-CLI-on-PATH requirement, the `ravion` provider binary and IAM permission to `secretsmanager:CreateSecret`, `GetSecretValue`, `PutSecretValue`, `DescribeSecret`, `TagResource` and `DeleteSecret` on that secret.

**The client secret is never an output.** `ravion_operator_client_id`, `ravion_operator_agent_id` and `ravion_operator_client_secret_id` are — all three are opaque identifiers the API documents as safe to expose. Note that the client id is the *shared* application's and is identical for every cluster in the organization; `ravion_operator_client_secret_id` is what distinguishes which credential a connecting agent presents.

#### Testing before the public chart exists

Two overrides, both designed for exactly this:

```hcl
# A chart directory on disk instead of the ECR Public reference. Anything that
# is not an `oci://` reference is treated as a filesystem path.
ravion_operator_chart_source = "/path/to/ravion/packages/operator/chart/operator"

# A gateway on your own machine instead of the production endpoint. Reachable
# from inside the cluster, so a tunnel or an in-cluster address, not localhost.
ravion_operator_endpoint = "ws://host.docker.internal:3001/operator/v1/connect"
```

`ravion_operator_chart_version` is ignored for a filesystem chart. Note that `ravion_operator_chart_source` must stay **publicly pullable** in production: customer clusters cannot pull from Ravion's private ECR.

Before publishing chart `0.5.11`, verify the cross-repository runtime-policy contract against its source directory. The check supplies obsolete raw Helm resource fields and confirms that the final `RVN_OPERATOR_EXECUTION_JOBS` JSON omits them while preserving the independent concurrency configuration:

```bash
OPERATOR_CHART_PATH=/path/to/ravion/packages/operator/chart/operator \
  ./tests/test_operator_chart_contract.sh
```

Pointing credential issuance at a local control plane is no longer a module input — it is `RAVION_BASE_URL`, see below.

#### Applying outside a Ravion pipeline

Inside a Ravion pipeline there is nothing to do: the runner injects `RAVION_API_KEY` (a short-lived JWT minted for the stack run) and `RAVION_BASE_URL`, and `tofu init` resolves the provider from Ravion's registry at `providers.ravion.com`.

Running `tofu apply` by hand with `ravion_operator_enabled = true` needs both exported:

```bash
export RAVION_BASE_URL="https://api.ravion.app"   # or http://localhost:8080 against a local api-go
export RAVION_API_KEY="<Ravion API key / JWT>"
```

For an **unreleased provider build** — a change you are testing out of the monorepo — skip the registry with a `dev_overrides` block, which makes `tofu init` unnecessary for the `ravion` provider (and prints a warning on every plan, which is expected):

```hcl
# ~/.terraformrc
provider_installation {
  dev_overrides {
    "providers.ravion.com/ravion/ravion" = "/path/to/ravion/packages/terraform-provider-ravion"
  }
  direct {}
}
```

```bash
cd /path/to/ravion/packages/terraform-provider-ravion
go build -o terraform-provider-ravion
```

To exercise the real registry protocol instead of overriding it, that package's `localregistry/` serves a locally built provider as a registry.

#### Inline image updates

With `ravion_operator_self_update_enabled` on (the default), the control plane rolls each cluster's agent forward by patching Ravion Operator's own Deployment — a namespaced `Role` scoped by `resourceNames` to that one object, and the only write permission the chart creates by default. An apply that re-asserted the image tag would revert every staged rollout, so this module passes **no tag at all** by default and the chart (0.4.1+, `image.preserveOnUpgrade`) reads the image the release is already running back on every `helm upgrade` and re-emits it — registry and tag — once that release's rollout has settled. A fresh install starts at the chart's `appVersion` (the floor); every later apply leaves the version with whoever set it last. A release whose last rollout wedged is deliberately *not* preserved: the chart falls back to its floor, so a plain re-apply repairs it instead of re-asserting the image that could not start.

`ravion_operator_image_tag` is the one deliberate exception, and it is a **pin**:

- **While it is set, every apply asserts it** — including over a control-plane rollout that happened in between. Use it to hold a cluster at a version, on purpose.
- **Removing it hands the version back to the control plane** on the next apply: the chart is rendered with no tag and preserves whatever is running.
- Releases up to 0.8.3 instead ignored the tag after its first apply (`ignore_changes = [set]`), which froze the first tag ever applied into the state for good; an instance created back then may still carry the legacy `beacon_image_tag` (and an `image.repository` override in `beacon_helm_values`) in its advanced variables from a registry that no longer holds that tag. Remove both when upgrading.
- **To make Terraform the single owner of the version instead**, set `ravion_operator_self_update_enabled = false` and pin `ravion_operator_image_tag`. You then own keeping the agent current — Ravion supports two agent minor versions back.
- The running version is reported in every heartbeat, so a cluster stuck on an old build is visible in fleet health rather than discovered during an incident.

#### Namespace scoping and the deploy grant

`ravion_operator_namespace_scope` is the one value that turns a cluster-wide component into a bounded one, and it is enforced by Kubernetes rather than by the agent: non-empty renders **no observation ClusterRole at all**, one namespaced `Role`/`RoleBinding` per entry instead. A scoped install can read no `nodes` and no `namespaces`, so the node count in fleet health is reported as unknown; nothing else changes.

`ravion_operator_deploy_enabled` permits workload writes in `ravion_operator_deploy_namespaces`, falling back to `ravion_operator_namespace_scope`. This default scope excludes RBAC, namespaces and cluster-scoped resources. If both lists are empty, apply fails unless full management is explicitly enabled.

#### Durable executor Jobs and HA

The Ravion form exposes only **Ravion EKS Management** for Operator. Durable
executor Jobs and workload namespace bootstrap are enabled automatically;
customization uses **Advanced Terraform variables**. The module targets chart
`0.5.11` for execution-status watch RBAC and executor image prewarming, and enables
two-replica HA and full-cluster management with Jobs. Chart `0.5.11` must be
published before this module version is released or applied.
Self-update stays on in Job mode: Ravion rolls the agent forward and the chart
preserves the running image on later applies. Direct Terraform callers opt in with
`ravion_operator_execution_jobs_enabled = true`.

Direct Terraform callers select a chart from a successful Operator publishing run. Leave the execution image empty to use its bundled digest, or override it with a matching digest-qualified `image_ref`. Publication must finish before applying addons; an unpublished source chart requires an explicit digest.

```hcl
ravion_operator_enabled                = true
ravion_operator_deploy_enabled         = true
ravion_operator_deploy_namespaces      = ["app-prod"]
ravion_operator_execution_jobs_enabled = true
ravion_operator_chart_version          = "0.5.11"
ravion_operator_coordinator_enabled    = true
```

Job mode keeps self-update on (chart 0.5.0+). Only the elected coordinator patches the Deployment when Ravion assigns a version, and it pins new executor Jobs to the image digest it is itself running, so coordinators and executors never skew; the chart's bundled execution image is the floor a fresh install starts from and live-image preservation applies on later applies. With `ravion_operator_self_update_enabled = false` the chart instead uses the execution image for **both coordinators and executors**, overriding live-image preservation. The stable enrollment ID is passed as `cluster.installationId` and exposed as `ravion_operator_installation_id`.

HA requires a replica-aware gateway and runs a fixed number of coordinators, two by default, placed the way Karpenter places itself: one per node, spread across zones, tolerating a `CriticalAddonsOnly` system node group, at `system-cluster-critical` priority, and never on a node Karpenter provisioned. A coordinator therefore can never hold an autoscaled node hostage, and a replica with no eligible node stays Pending until one appears; nothing sizes the count to the cluster or adds a node. The install needs a node group Karpenter does not manage, which the `compute/eks` system node group provides with two nodes by default; with `system_node_labels` set the coordinators are pinned to it by node selector. Set `system_node_count` (the `rvn-eks-addons` definition maps it from the cluster's system node minimum) and the coordinator count is capped to it. When the cap leaves one coordinator, distinct-node placement is dropped too, so a self-update can surge onto the same node. The Karpenter controller is capped the same way (at most 2). Without the cap, a cluster with a single eligible node needs `ravion_operator_coordinator_replicas = 1`, and with self-update on also `ravion_operator_coordinator_distinct_nodes_enabled = false` so the rollout can surge. With two replicas there, the second pod is permanently Pending, the Deployment never settles, and a rollout cannot complete. Disabling distinct nodes drops the placement rules and permits custom affinity through `ravion_operator_helm_values`.

Each coordinator requests 500m CPU/1Gi memory and limits at 2 CPU/2Gi. Ravion's runtime policy always supplies resources for newly created executor Jobs; its current fleet defaults request 100m CPU/128Mi memory/1Gi ephemeral storage and limit at 2 CPU/2Gi/20Gi. Nodes still need enough free resources to schedule the pods. The module never emits executor resources into Helm configuration, so Ravion can retune them without a chart or module release. Existing Jobs remain immutable.

The old raw Helm fields `executionJobs.resources` and `executionJobs.resourcesSource` are accepted as inert upgrade residue but chart `0.5.11` deliberately omits both from `RVN_OPERATOR_EXECUTION_JOBS`; they cannot pin executor sizing. Concurrency remains independent: `executionJobs.maxConcurrent` and `settingsSource` continue to control whether capacity is runtime-managed or locally pinned.

Optional `ravion_operator_warm_capacity` runs low-priority pause placeholders that Karpenter can schedule before a rollout. Its default eight 100m CPU/256Mi/1Gi slots are sized for six executors plus a 100% surge of the default two-pod web service. This is a schedulability guarantee only when placeholders land on nodes eligible for those executors and app pods, and those workloads have priority greater than the placeholder class's `-10`; aggregate capacity elsewhere cannot satisfy placement constraints and equal/lower-priority pods cannot preempt it. Without a `placement.node_selector` they go to the default Karpenter node pool, on its On-Demand capacity when it has any, where rollouts surge On-Demand baselines and executor Jobs land; `{}` places them anywhere. Tune slot count, requests, node selectors, tolerations and topology spread to match the workloads that must start immediately. The form's **Warm capacity** sets the slot count and size. Placeholders terminate with zero grace.

To also keep the executor image cached, enable the Operator chart's `prewarm.enabled` through `ravion_operator_helm_values`. The chart creates a lightweight DaemonSet; the elected coordinator updates only its image to the exact digest it is running, including after self-update. Configure `prewarm.nodeSelector` and `prewarm.tolerations` for eligible executor nodes. This is asynchronous: newly added nodes and a newly updated digest still need their first pull. It requires coordinator mode and an image containing `operator prewarm` (introduced in 0.5.11).

```hcl
ravion_operator_helm_values = [yamlencode({
  prewarm = {
    enabled = true
    nodeSelector = { "karpenter.sh/nodepool" = "default" }
  }
})]
```

Drain inline deployments and remediation before enabling Jobs. Drain durable executions before changing execution mode, management scope or retained capacity. Preserve the Operator namespace, `rvn-installation` identity, execution records and ownership/capacity Leases during migration. Missing workers or an uncertain mutation are not permission to delete ownership and launch a competing writer.

The Ravion form enables **full-cluster management** by default with Jobs. Direct Terraform callers enable `ravion_operator_full_management_enabled` and leave both observation and deployment namespace lists empty. This grants wildcard Kubernetes RBAC for CRDs, RBAC, namespaces, custom resources and workloads, using one installation-wide mutation lane. Null executor capacity automatically selects 1 for full management or 4 for namespace-scoped Jobs (up to 64 with an override). Capacity limits admission; it does not provision nodes or ensure pods can be scheduled.

To restrict a Ravion installation, use **Advanced Terraform variables**:

```hcl
ravion_operator_full_management_enabled = false
ravion_operator_deploy_namespaces       = ["app-prod"]
```

Existing form-level execution mode, namespace bootstrap, image, chart, scope and HA choices are replaced by managed defaults; preserve custom settings through advanced overrides before upgrading. Existing retained capacity must be preserved explicitly or migrated after draining executions.

To use legacy inline execution, set these advanced overrides together:

```hcl
ravion_operator_execution_jobs_enabled  = false
ravion_operator_full_management_enabled = false
ravion_operator_coordinator_enabled     = false
ravion_operator_deploy_namespaces       = ["app-prod"]
```

Set `ravion_operator_namespaces_creation_enabled = false` to disable Terraform
workload namespace bootstrap. Self-update can be disabled with
`ravion_operator_self_update_enabled = false`.

The web, worker and cron modules continue to submit their existing Git-sourced Helm definitions through `aws:eks`. The control plane selects the eligible Operator enrolled for the cluster ARN and packages the chart for it. No new deployment discriminator or installation-ID field is supported in that module deploy schema. Provider-neutral prepared deployments are a separate API path, not yet a general-purpose module deployment type.

Values this module does not surface directly — `portForward.enabled`, `helmInventory.enabled`, `redaction.extraPatterns`, `image.repository`, coordinator resources, tolerations and `prewarm.resources` — go through `ravion_operator_helm_values`. Read the chart's `README.md` before enabling any of the opt-in capabilities. Coordinator resources, image-prewarm pod resources and `ravion_operator_warm_capacity` placeholder resources are independent of executor Job resources and remain locally configurable. Obsolete raw `executionJobs.resources` and `executionJobs.resourcesSource` values are ignored; executor Job sizing always comes from Ravion's runtime policy.

The Ravion form uses **Ravion EKS Management** to control both Operator installation and deployments; the deployment flag follows the management toggle, including upgrades from a separately disabled deployments flag. Image/chart selection, executor Jobs, namespace bootstrap, HA and full management are automatic. Execution mode, namespace bootstrap, inline self-update, image/chart, scope, HA, capacity and Helm customization are available through **Advanced Terraform variables**.

#### Rotating and revoking

Rotation is now **replacement of the credential resource** — the control plane revokes the outgoing secret as it mints the new one, and the same apply rewrites both the Kubernetes Secret and the Secrets Manager mirror.

| Situation | What to do |
|---|---|
| **Routine rotation / compromised secret** | `tofu apply -replace='module.eks_addons.ravion_operator_credential.this[0]'`. The create mints a new secret and the control plane deletes the previous one — there is no `409` and no destroy-first step. The agent reconnects with the new pair when its Secret is updated. |
| **Credential lost with Terraform state** | The same replace. The secret cannot be re-read, ever — not by this module and not by Ravion — so recovery is always minting a new one. Nothing is stuck: the create does not conflict with the existing agent row, and `ravion_operator_agent_id` survives, so the cluster's history stays readable. |
| **Stop the agent now, without touching Terraform** | Ravion's kill switch, in the control plane: revoking the agent disables it and closes the live connection, and no token can be minted afterwards by anyone holding any secret. A disabled agent that reconnects is still admitted and then immediately handed its disable directive, so re-enabling never requires a customer to run `helm upgrade` during an incident. |
| **Offboard permanently** | `ravion_operator_enabled = false` and apply. Destroying `ravion_operator_credential` revokes the credential server-side, and the same apply removes both Helm releases (the agent and its Secret) and deletes the Secrets Manager mirror with no recovery window — the name is deterministic, so a 30-day window would block re-enabling Ravion Operator on this cluster for a month. |

Unlike the previous curl-based enrollment, turning the flag off **does** revoke the credential, because the destroy runs through the provider. The Ravion Operator row itself is retained (disabled) so the cluster's history is not orphaned.

## Requirements

| Name               | Version   |
| ------------------ | --------- |
| opentofu/terraform | >= 1.10.0 |
| aws                | >= 6.0    |
| helm               | >= 3.0    |
| ravion (`providers.ravion.com/ravion/ravion`) | = 0.0.3-rc.1 — used by `ravion_operator_enabled` and `use_ravion_managed_domains`; configured entirely from `RAVION_BASE_URL` / `RAVION_API_KEY` |

The Ravion provider is downloaded from the production registry, including when
`RAVION_BASE_URL` points to a development API. No local provider registry is needed.
The committed lock file verifies the immutable release packages.

For an existing workspace whose state references the former development provider
address, migrate that address before applying this module version:

```sh
tofu state replace-provider \
  'ravion-providers.ngrok.app/ravion/ravion' \
  'providers.ravion.com/ravion/ravion'
```

Run this against the existing configured remote workspace. It changes the provider
address in state without recreating infrastructure. New workspaces and runs that
failed during initialization have no provider resources to migrate.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|----------|
| cluster_name | Name of the existing EKS cluster. | `string` | n/a | yes |
| region | AWS region. When null, the provider's configured region is used. | `string` | `null` | no |
| tags | Tags applied to created resources and Karpenter-launched instances. | `map(string)` | `{}` | no |
| topology_aware_routing_enabled | Patch `kube-dns` with `trafficDistribution: PreferClose` so DNS stays zone-local (CoreDNS pods are spread by `compute/eks`). | `bool` | `true` | no |
| system_node_count | Minimum size of the system node group. Caps Karpenter's controller replicas (at 2) and the HA coordinators to the nodes they can run on. Null applies no cap. | `number` | `null` | no |
| system_node_labels | Labels identifying the system node group. Add-ons prefer it; HA coordinators on distinct nodes are pinned to it. Ignored when system_node_count is 0. Empty sets no preference. | `map(string)` | `{}` | no |
| addon_placement_enabled | Require On-Demand capacity for add-on controllers and stores, prefer the system node group, and tolerate `CriticalAddonsOnly`. | `bool` | `true` | no |
| addon_resilience_enabled | Priority classes, two-replica controllers behind disruption budgets, do-not-disrupt stores, sized requests and Karpenter node repair (see Add-on resilience). | `bool` | `true` | no |
| addon_stateful_node_pool_enabled | Run Prometheus, Loki, Tempo and the Thanos compactor on a dedicated, tainted On-Demand NodePool of ≥16 GiB nodes (see Nodes for the stores). Needs Karpenter with its default NodePool and add-on placement. | `bool` | `true` | no |
| addon_stateful_node_pool_expire_after | Age at which Karpenter replaces a stateful add-on node (`720h`, `1h30m`), or `Never` (see Nodes for the stores). | `string` | `"Never"` | no |
| addon_stateful_node_pool_termination_grace_period | Longest a stateful add-on node may take to drain before Karpenter deletes the stores that block it. Null waits indefinitely (see Nodes for the stores). | `string` | `"1h"` | no |
| kubectl_image | kubectl image (`repository:tag`) for the `kube-dns` patch Jobs and the volume resizer. | `string` | `registry.k8s.io/kubectl:v1.36.4` | no |
| karpenter_enabled | Install Karpenter end to end. | `bool` | `true` | no |
| ravion_runner_role_arn | IAM role assumed by `aws eks get-token` for Kubernetes API authentication. | `string` | `null` | no |
| aws_load_balancer_controller_enabled | Install the AWS Load Balancer Controller without any shared load balancer (it installs automatically with one). | `bool` | `false` | no |
| aws_load_balancer_controller_chart_version | aws-load-balancer-controller chart version. CRDs are upgraded from the same version and retained on uninstall. | `string` | `"3.5.0"` | no |
| aws_load_balancer_controller_namespace / aws_load_balancer_controller_service_account | Must match the Pod Identity association from `compute/eks`. | `string` | `"kube-system"` / `"aws-load-balancer-controller"` | no |
| aws_load_balancer_controller_helm_values | Extra YAML docs merged into the chart values. | `list(string)` | `[]` | no |
| karpenter_controller_namespace | Namespace for the controller and its Pod Identity association. | `string` | `"kube-system"` | no |
| karpenter_controller_service_account | Service account for the controller and its Pod Identity association. | `string` | `"karpenter"` | no |
| karpenter_chart_version | Karpenter (and karpenter-crd) chart version. | `string` | `"1.14.1"` | no |
| karpenter_node_role_additional_managed_policy_arns | Extra managed policies on the Karpenter node role. | `list(string)` | `[]` | no |
| karpenter_interruption_queue_name | Override interruption queue name (`karpenter-<cluster>` when null). | `string` | `null` | no |
| karpenter_interruption_queue_message_retention_seconds | Interruption queue retention. | `number` | `300` | no |
| karpenter_interruption_queue_alarm_creation_enabled | Create a CloudWatch message-age alarm for the Karpenter interruption queue. | `bool` | `true` | no |
| karpenter_interruption_queue_alarm_age_threshold_seconds | Maximum oldest-message age in seconds before entering ALARM; evaluated over one 60-second period. | `number` | `60` | no |
| karpenter_interruption_queue_alarm_actions | Action ARNs invoked when the interruption queue enters ALARM. Empty disables direct actions. | `list(string)` | `[]` | no |
| karpenter_interruption_queue_alarm_ok_actions | Action ARNs invoked when the interruption queue returns to OK. Empty disables direct recovery actions. | `list(string)` | `[]` | no |
| karpenter_helm_values | Extra YAML docs merged into the Karpenter chart values. | `list(string)` | `[]` | no |
| karpenter_default_node_pool_creation_enabled | Create the default NodePool + EC2NodeClass. | `bool` | `true` | no |
| node_subnet_ids | Private subnets for the default NodePool and internal load balancers. Required when Karpenter's default NodePool, the private ALB, or the private NLB is enabled. | `list(string)` | `null` | no |
| cluster_security_group_id | Cluster security group for Karpenter nodes and load-balancer-to-pod ingress. Required when Karpenter's default NodePool or any shared load balancer is enabled. | `string` | `null` | no |
| karpenter_default_node_pool | Default NodePool settings (capacity types, categories, arch, CPU limit, expiry, consolidation, smallest instance memory in MiB: 8192 by default, 0 for no floor). | `object` | `{}` | no |
| karpenter_spot_warm_min_instances | Minimum warm Spot instances in a static NodePool; zero removes it. | `number` | `0` | no |
| eso_enabled | Install the External Secrets Operator, its Pod Identity role, and the Ravion ClusterSecretStores. | `bool` | `true` | no |
| eso_chart_version | external-secrets chart version. | `string` | `"2.11.0"` | no |
| eso_namespace | Namespace the operator is installed into (created if missing). | `string` | `"external-secrets"` | no |
| eso_service_account | Controller service account; must match the Pod Identity association. | `string` | `"external-secrets"` | no |
| eso_secret_and_parameter_arns | Secrets Manager / SSM ARNs (wildcards allowed) the operator may read. Empty means account- and region-wide read. | `list(string)` | `[]` | no |
| eso_kms_key_arns | Customer-managed KMS keys the operator may decrypt with. | `list(string)` | `[]` | no |
| eso_cluster_secret_stores_creation_enabled | Create the Ravion ClusterSecretStores. | `bool` | `true` | no |
| eso_secrets_manager_store_name | Name of the cluster-scoped Secrets Manager store (the app-chart default). | `string` | `"ravion-aws"` | no |
| eso_parameter_store_store_name | Name of the cluster-scoped Parameter Store store. | `string` | `"ravion-aws-parameter-store"` | no |
| eso_helm_values | Extra YAML docs merged into the external-secrets chart values. | `list(string)` | `[]` | no |
| ebs_csi_driver_enabled | Install the aws-ebs-csi-driver add-on + Pod Identity role, for the Prometheus and Tempo volumes among others. | `bool` | `true` | no |
| ebs_csi_addon_version / ebs_csi_addon_configuration_values | EBS CSI pin / JSON overrides. Null tracks the latest version compatible with the cluster. | `string` | `null` | no |
| ebs_default_storage_class_enabled | Create the encrypted, expandable `gp3` StorageClass and make it the cluster default (with EBS CSI). | `bool` | `true` | no |
| statefulset_volume_expansion_enabled | Grow StatefulSet volumes online when a deploy raises their `volumeClaimTemplates` storage (with EBS CSI, Kubernetes 1.36+). | `bool` | `true` | no |
| busybox_image | Static busybox image that supplies a shell to the volume resizer. | `string` | `"public.ecr.aws/docker/library/busybox:1.37.0-musl"` | no |
| logs_providers | Where container logs go: any of `loki`, `cloudwatch`, `grafana_cloud`, `datadog`, `new_relic`, `otlp`. `[]` turns logs off. Null falls back to the deprecated `logs_enabled`. | `list(string)` | `["loki"]` | no |
| metrics_providers | Where metrics go: any of `prometheus`, `mimir`, `amp`, `cloudwatch`, `grafana_cloud`, `datadog`, `new_relic`, `otlp`. `[]` turns metrics off. Null falls back to the deprecated `metrics_enabled`. | `list(string)` | `["prometheus"]` | no |
| traces_destinations | Where workload traces go, one entry per destination: `{ destination, ... }` with `destination` one of `tempo`, `xray`, `grafana_cloud`, `datadog`, `new_relic`, `otlp`, and that destination's own settings. Tempo: `retention_days`, `storage_backend` (`s3` or `local`), `s3_bucket_name`, `persistence_enabled`, `persistence_size`, `storage_class`, `metrics_generator_enabled`, `chart_version`, `helm_values`. X-Ray: `region`. Grafana Cloud: `url`, `user`, `token_secret_arn`. Datadog: `site`, `api_key_secret_arn`. New Relic: `new_relic_region`, `license_key_secret_arn`. OTLP: `endpoint`, `headers_secret_arn`. A vendor that is also a logs or metrics destination uses that signal's site and secret. A non-empty list runs the OTLP collector with an in-cluster receiver; the receiver authenticates no sender. | list of objects (`any`, so the Tempo card's free-form `helm_values` never has to share a type with the other cards) | `[{ destination = "tempo" }]` | no |
| otlp_collector_helm_values | Extra YAML documents for the OTLP collector: resources, replicas, placement, processors. | `list(string)` | `[]` | no |
| thanos_image | Image of the Prometheus sidecar, Query, Store Gateway and Compactor. | `string` | `"quay.io/thanos/thanos:v0.42.4"` | no |
| thanos_helm_values | Extra YAML documents for the local Thanos chart: resources, placement, the Compactor's volume. The Compactor stays a singleton. | `list(string)` | `[]` | no |
| tempo_service_account / tempo_resources | Tempo's service account (`ravion-tempo`) and pod resources; the tempo destination's `cpu_request`, `memory_request` and `memory_limit` take precedence. `GOMEMLIMIT` is 90% of a memory limit in Mi or Gi. | | | no |
| tempo_helm_values | Extra YAML documents merged into the Tempo chart values, after the module's own and the tempo destination's `helm_values`. | `list(string)` | `[]` | no |
| observability_namespace | Namespace for the collectors, the log store, and the materialized vendor credentials. Null shares Ravion Operator's namespace, which is what keeps Loki's Service URL stable. | `string` | `null` | no |
| logs_excluded_namespaces | Namespaces no log collector reads from, for every destination. | `list(string)` | `["kube-system", "kube-node-lease", "amazon-cloudwatch", "ravion-operator", "ravion-beacon"]` | no |
| logs_loki | `{ retention_days, s3_bucket_name, persistence_enabled, persistence_size }`. Falls back to the flat `log_retention_days` / `loki_s3_bucket_name` / `loki_persistence_*`. | `object` | `{}` | no |
| logs_cloudwatch | `{ retention_days, log_group_name }`. Default group `/ravion/eks/<cluster>`, retention a year. | `object` | `{}` | no |
| logs_grafana_cloud / metrics_grafana_cloud | `{ url, user, token_secret_arn, stack_url }` — the Loki push URL / Prometheus remote-write URL, the tenant id, the Secrets Manager ARN of the token, and the stack URL used for the deep link. | `object` | `{}` | no |
| logs_datadog / metrics_datadog | `{ site, api_key_secret_arn }`. Shared between the signals: whichever is set wins for both. | `object` | `{}` | no |
| logs_new_relic / metrics_new_relic | `{ region, license_key_secret_arn }`, region `us` or `eu`. | `object` | `{}` | no |
| logs_opensearch | `{ endpoint, index_prefix }`. The domain endpoint and index; requests are signed with `logs_opensearch_role_arn`. | `object` | `{}` | no |
| logs_splunk | `{ hec_url, hec_token_secret_arn, index }`. | `object` | `{}` | no |
| metrics_prometheus | `{ retention_days, storage_size, storage_class, endpoint, s3_storage_enabled, s3_bucket_name, s3_retention_days }`: 15 days locally, 50Gi, the managed `gp3` class or the cluster default, and Thanos history in S3 for 365 days. `endpoint` points at a Prometheus you already run and skips every managed metrics store. | `object` | `{}` | no |
| prometheus_chart_version / prometheus_helm_values | prometheus-community/prometheus chart version and value overrides. | `string` / `list(string)` | `"29.33.0"` / `[]` | no |
| prometheus_resources | `{ requests = { cpu, memory }, limits = { memory } }` for each Prometheus server replica; Karpenter sizes its node from the request. Applied with `addon_resilience_enabled`. | `object` | 500m / 10Gi, limit 10Gi | no |
| metrics_mimir | `{ retention_days, s3_bucket_name, storage_class, zones }`: 365 days of history, a created bucket, the managed `gp3` class or the cluster default, and no zone pinning. `zones` takes three or more availability zones, one copy of every sample in each. | `object` | `{}` | no |
| mimir_chart_version / mimir_helm_values | grafana/mimir-distributed chart version and value overrides: caches, other per-component resources. | `string` / `list(string)` | `"6.2.0"` / `[]` | no |
| mimir_ingester_resources | `{ requests = { cpu, memory }, limits = { memory } }` for each ingester; also sets `GOMEMLIMIT` (90%) and the early compaction threshold. Applied with `addon_resilience_enabled`. | `object` | 1 / 6Gi, limit 6Gi | no |
| mimir_ingester_replicas | Number of ingesters, at least 3. | `number` | `3` | no |
| mimir_helm_timeout_seconds | Seconds an apply waits for the Mimir release. Ingesters restart one at a time, each replaying its WAL; allow about 300 seconds per ingester when raising `mimir_ingester_replicas`. 300-3600. | `number` | `1200` | no |
| mimir_ingester_max_series | In-memory series one ingester holds before refusing new ones. `0` is no limit. | `number` | `0` | no |
| mimir_store_gateway_resources | `{ requests = { cpu, memory }, limits = { memory } }` for each store-gateway; also sets `GOMEMLIMIT` (90% of the limit). Applied with `addon_resilience_enabled`. | `object` | 500m / 2Gi, limit 3Gi | no |
| prometheus_replicas | Prometheus replicas when Thanos is on, each receiving every sample (see Highly available Prometheus); 1 without Thanos. 1–3. | `number` | `2` | no |
| logs_otlp / metrics_otlp | `{ endpoint, headers_secret_arn }`. The secret holds the value of an `Authorization` header. | `object` | `{}` | no |
| metrics_amp | `{ workspace_id, region, alias }`. Falls back to the flat `amp_workspace_id` / `amp_region` / `amp_alias`. | `object` | `{}` | no |
| metrics_cloudwatch | `{ enhanced_observability_enabled, application_signals_enabled, application_signals_namespaces, addon_version, addon_configuration_values }`. Auto-Monitor stays off unless Application Signals is enabled with no namespace list. | `object` | `{}` | no |
| otel_logs_collector_service_account / _resources / _helm_values | The log collector's identity, sizing, and value overrides. | mixed | `"ravion-otel-logs-collector"` / requests `100m`/`128Mi`, limit `512Mi` / `[]` | no |
| otel_contrib_image_repository / otel_contrib_image_tag / otel_contrib_command_name | The upstream contrib collector image, used by the log collector and by the metrics collector when a vendor exporter the AWS Distro lacks is selected. Overridden tags must be 0.149.0 or newer (ADOT v0.50.0 or newer), because the module uses the current `file_log`, `k8s_attributes` and `otlp_http` component names. | `string` | `"docker.io/otel/opentelemetry-collector-contrib"` / `"0.161.0"` / `"otelcol-contrib"` | no |
| cloudwatch_observability_addon_version / cloudwatch_observability_addon_configuration_values | CloudWatch Observability pin / JSON overrides; null tracks the latest version compatible with the cluster. Fallbacks for the `metrics_cloudwatch` fields of the same name. | `string` | `null` | no |
| amp_workspace_id | Existing AMP workspace to write into. Null creates one aliased `ravion-<cluster>`. | `string` | `null` | no |
| amp_region | Region the AMP workspace lives in. Null uses the cluster's region. | `string` | `null` | no |
| amp_alias | Alias for the created workspace. Null uses `ravion-<cluster_name>`. | `string` | `null` | no |
| metrics_namespace | Namespace for the metrics components. Null shares Ravion Operator's namespace. | `string` | `null` | no |
| scrape_interval_seconds | Scrape interval for every job (15-300). The first cost lever. | `number` | `60` | no |
| metrics_additional_allowlist | Extra whole-name metric regexes appended to the curated allow-list on every job. | `list(string)` | `[]` | no |
| otel_collector_chart_version | Community opentelemetry-collector chart version. | `string` | `"0.173.1"` | no |
| otel_collector_image_repository / otel_collector_image_tag / otel_collector_command_name | Metrics collector image and entrypoint. Null lets the module choose: the AWS Distro (which ships `sigv4auth`) for an AMP-only selection, contrib when a vendor exporter it lacks is selected. | `string` | `null` | no |
| otel_collector_service_account | Collector service account; the Pod Identity association binds to this name. | `string` | `"ravion-otel-collector"` | no |
| otel_collector_resources | Collector requests and limits. A memory limit is set by default because `memory_limiter` sizes itself against it. | `object` | requests `100m`/`256Mi`, limit `512Mi` | no |
| otel_collector_helm_values | Extra YAML docs merged into the collector chart values. | `list(string)` | `[]` | no |
| kube_state_metrics_enabled | Install kube-state-metrics alongside the collector (the source of every `kube_*` series). | `bool` | `true` | no |
| kube_state_metrics_chart_version | prometheus-community/kube-state-metrics chart version. | `string` | `"8.5.0"` | no |
| kube_state_metrics_helm_values | Extra YAML docs merged into the kube-state-metrics chart values. | `list(string)` | `[]` | no |
| grafana_role_creation_enabled | Create the IAM role Amazon Managed Grafana assumes to read the workspace and log groups. | `bool` | `false` | no |
| grafana_source_account_id | Account whose Grafana workspaces may assume that role (`aws:SourceAccount`). Null uses this account. | `string` | `null` | no |
| grafana_access | `{ enabled, method, hostname, load_balancer, listener_rule_priority, ingress_class_name, ingress_annotations, ingress_tls_secret_name }` — serve the in-cluster Grafana over HTTPS at `hostname`. `method = "load_balancer"` (default) routes it on the `private` (default) or `public` ALB's HTTPS listener, a null priority letting AWS assign one; `"ingress"` gives it an Ingress of `ingress_class_name` (the cluster default when null), such as `tailscale`. | `object` | `{}` | no |
| grafana_auth_providers | One entry per way to sign in: `provider` (`basic` for username and password, which takes no other field, or an OAuth provider: `google`, `github`, `gitlab`, `azuread`, `okta`, `generic_oauth`), `client_id` and `client_secret_arn` (or `GF_AUTH_<PROVIDER>_CLIENT_ID` and `GF_AUTH_<PROVIDER>_CLIENT_SECRET` in `grafana_secrets`), and Grafana's own settings for it: `tenant_id` (Entra ID), `url` (Okta org, self-managed GitLab), `name`, `auth_url`, `token_url`, `api_url`, `scopes` (generic), `allowed_domains`, `allowed_groups`, `allowed_organizations`, `team_ids`, `role_attribute_path`, and a verbatim `settings` map. | `list(object)` | `[{ provider = "basic" }]` | no |
| grafana_default_role | The role an account gets the first time it signs in through an OAuth provider: `Viewer`, `Editor` or `Admin`. | `string` | `"Viewer"` | no |
| grafana_environment_variables | Plain environment variables for Grafana, `{ name, value }` objects as an EKS workload's `environment_variables`. | `list(object)` | `[]` | no |
| grafana_secrets | Secret environment variables for Grafana, `{ name, value_from }` objects as an EKS workload's `secrets`: a full Secrets Manager or SSM Parameter Store ARN, read through External Secrets. A Secrets Manager ARN may end in `:<json key>:<version stage>:<version id>`. | `list(object)` | `[]` | no |
| logs_enabled | Collect container logs with Alloy into an in-cluster Loki storing to S3 in this account. | `bool` | `false` | no |
| loki_s3_bucket_name | Existing bucket for log chunks and index. Null creates `ravion-loki-<cluster>-<account>`. | `string` | `null` | no |
| log_retention_days | How long logs stay queryable. Enforced by Loki's compactor; the bucket expires a week later as a backstop. | `number` | `365` | no |
| load_balancer_access_logs_retention_days | Days the created load balancer access log buckets keep their objects. | `number` | `365` | no |
| logs_namespace | Namespace for Loki and Alloy. Null shares Ravion Operator's namespace. | `string` | `null` | no |
| loki_chart_version | grafana/loki chart version. | `string` | `"7.3.0"` | no |
| loki_service_account | Loki's service account; the Pod Identity association binds to this name. | `string` | `"ravion-loki"` | no |
| loki_resources | Loki requests and limits. `GOMEMLIMIT` is 90% of a memory limit in Mi or Gi. | `object` | requests `200m`/`512Mi`, limit `1Gi` | no |
| loki_persistence_enabled | Give Loki a PVC. Null turns it on whenever the gp3 StorageClass exists (`ebs_csi_driver_enabled`); off mounts an `emptyDir` at `/var/loki`. Switching recreates the StatefulSet. | `bool` | `null` | no |
| loki_persistence_size | Size of Loki's local working volume — PVC size when persistence is on, `emptyDir` size limit when off. | `string` | `"10Gi"` | no |
| loki_helm_values | Extra YAML docs merged into the Loki chart values. | `list(string)` | `[]` | no |
| alloy_chart_version | grafana/alloy chart version. | `string` | `"1.12.1"` | no |
| alloy_resources | Per-node Alloy requests and limits (multiplied by node count). | `object` | requests `100m`/`128Mi`, limit `512Mi` | no |
| alloy_helm_values | Extra YAML docs merged into the Alloy chart values. | `list(string)` | `[]` | no |
| grafana_enabled | Install Grafana in the cluster, preprovisioned with a datasource per selected Loki, Prometheus, Tempo and AMP store. | `bool` | `false` | no |
| grafana_chart_version | grafana chart version, from the grafana-community repository. Chart 13 runs the distroless image with a read-only root filesystem, so `GF_*__FILE` variables and `GF_INSTALL_PLUGINS` passed through `grafana_helm_values` no longer work. | `string` | `"13.2.5"` | no |
| grafana_namespace | Namespace for the in-cluster Grafana. Null shares Ravion Operator's namespace. | `string` | `null` | no |
| grafana_service_account | Grafana's service account; the AMP Pod Identity association binds to this name. | `string` | `"ravion-grafana"` | no |
| grafana_helm_values | Extra YAML docs merged into the Grafana chart values (admin secret, plugins, volume size). | `list(string)` | `[]` | no |
| grafana_resources | `{ cpu_request, memory_request, memory_limit }` for Grafana. Applied with `addon_resilience_enabled`. | `object` | `100m` / `256Mi`, limit `512Mi` | no |
| ravion_operator_enabled | Mint the cluster's Ravion Operator credential (via the `ravion` provider) and install the Ravion Operator. | `bool` | `false` | no |
| ravion_operator_endpoint | WebSocket endpoint the agent dials. | `string` | `"wss://websockets.ravion.com/operator/v1/connect"` | no |
| ravion_operator_chart_source | Public OCI reference, or a filesystem chart path for local testing. | `string` | `"oci://public.ecr.aws/a8z1i1r2/operator"` | no |
| ravion_operator_chart_version | Ravion Operator **chart** version (not the agent version), pinned per module release. Null resolves the latest; ignored for a filesystem chart. | `string` | `"0.5.11"` | no |
| ravion_operator_namespace | Namespace for the agent and its credential Secret (created if missing). Shared observability components use it by default. | `string` | `"ravion-operator"` | no |
| ravion_operator_namespaces_creation_enabled | Create missing observation and deployment namespaces before installing Operator RBAC; reuse existing namespaces and retain created namespaces on removal. | `bool` | `true` | no |
| ravion_operator_namespace_scope | Namespaces the agent may observe. Empty is cluster-wide; non-empty renders namespaced Roles and no observation ClusterRole at all. | `list(string)` | `[]` | no |
| ravion_operator_deploy_enabled | Enable in-cluster deployments. | `bool` | `false` | no |
| ravion_operator_deploy_namespaces | Allowed namespaces; falls back to observation scope. Both lists must be empty for full management. | `list(string)` | `[]` | no |
| ravion_operator_execution_jobs_enabled | Durable isolated executor Jobs. | `bool` | `false` | no |
| ravion_operator_execution_image | Optional digest-pinned coordinator/executor image override; empty uses the published chart's bundled digest. | `string` | `""` | no |
| ravion_operator_execution_max_concurrent | Pins how many releases deploy at once, 1-64. Null lets the Ravion control plane decide (currently 12). | `number` | `null` | no |
| ravion_operator_warm_capacity | Optional low-priority capacity reservation with configurable slots, requests and placement. | `object` | disabled | no |
| ravion_operator_coordinator_enabled | Elected HA coordinators; requires Job mode. | `bool` | `false` | no |
| ravion_operator_coordinator_replicas | Fixed coordinator count, 1-9; use 1 on a single eligible node. | `number` | `2` | no |
| ravion_operator_coordinator_distinct_nodes_enabled | Karpenter-style placement: one per node, zone spread, never on a Karpenter-provisioned node. | `bool` | `true` | no |
| ravion_operator_full_management_enabled | Explicit wildcard Kubernetes RBAC and a single retained mutation lane. | `bool` | `false` | no |
| ravion_operator_exec_enabled | Grant `create` on `pods/exec` — the only way Ravion Operator can run a command inside a container. | `bool` | `false` | no |
| ravion_operator_self_update_enabled | Let the control plane roll the agent forward by patching its own Deployment. | `bool` | `true` | no |
| ravion_operator_image_tag | Agent image tag **pin**: asserted on every apply while set, released back to the control plane when removed (see above). Null: a fresh install starts at the chart's `appVersion` and upgrades keep the running image. | `string` | `null` | no |
| ravion_operator_helm_values | Extra YAML docs merged into the Ravion Operator chart values (`portForward`, `helmInventory`, `redaction`, `image.repository`, …). | `list(string)` | `[]` | no |
| ravion_operator_project_id / ravion_operator_environment_id / ravion_operator_aws_account_record_id | Ravion record ids recorded on the agent when its credential is minted. Optional. | `string` | `null` | no |
| public_subnet_ids | Public subnets for internet-facing load balancers. Required when the public ALB or public NLB is enabled. | `list(string)` | `[]` | no |
| load_balancer_deletion_protection_enabled | Deletion protection on the shared load balancers. | `bool` | `false` | no |
| load_balancer_alarm_actions | Action ARNs (up to 5) invoked when a shared ALB alarm (5xx, response time, unhealthy targets) enters ALARM. | `list(string)` | `[]` | no |
| load_balancer_alarm_ok_actions | Action ARNs (up to 5) invoked when a shared ALB alarm returns to OK. | `list(string)` | `[]` | no |
| name | Name slug for everything the stack creates: load balancers and security groups (`<name>-pub`, `<name>-priv`, `<name>-pub-nlb`, `<name>-priv-nlb`), Pod Identity roles, Loki bucket, log group, AMP alias, Karpenter queue; defaults to the cluster name. Up to 23 characters. | `string` | `null` | no |
| public_alb_creation_enabled / private_alb_creation_enabled | Create a shared public / private ALB. | `bool` | `false` | no |
| public_alb_https_enabled / private_alb_https_enabled | HTTPS listener (with HTTP→HTTPS redirect). | `bool` | `false` | no |
| public_alb_certificate_arns / private_alb_certificate_arns | ACM certificates for the HTTPS listener (first is default, rest SNI). | `list(string)` | `[]` | no |
| use_ravion_managed_domains | Issue a Ravion-managed wildcard certificate for the cluster and serve it as the default certificate on the selected ALB's HTTPS listener (BYO certificates stay attached via SNI). Requires exactly one HTTPS-enabled ALB. | `bool` | `false` | no |
| ravion_cluster_name | Leaf for the cluster wildcard domain (`<leaf>-<hash>.<apex>`). Defaults to the module instance given id, then `name`. | `string` | `null` | no |
| ravion_aws_account_id / ravion_aws_region | Ravion AWS account record id and region the wildcard certificate is issued in. The region defaults to the module region. | `string` | `null` | no |
| module_instance_id / module_instance_given_id | Ravion module instance id and given id (injected by the runner as `TF_VAR_*`). Required for managed domains. | `string` | `null` | no |
| public_alb_ssl_policy / private_alb_ssl_policy | HTTPS listener SSL policy. | `string` | `"ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"` | no |
| public_alb_idle_timeout / private_alb_idle_timeout | ALB idle timeout in seconds. | `number` | `60` | no |
| public_alb_ingress_cidr_blocks | IPv4 CIDRs allowed to reach the public ALB. | `list(string)` | `["0.0.0.0/0"]` | no |
| private_alb_ingress_cidr_blocks | IPv4 CIDRs allowed to reach the private ALB. | `list(string)` | RFC1918 ranges | no |
| public_alb_ingress_ipv6_cidr_blocks / private_alb_ingress_ipv6_cidr_blocks | IPv6 ingress CIDRs. | `list(string)` | `["::/0"]` / `[]` | no |
| public_alb_ingress_security_group_ids / private_alb_ingress_security_group_ids | Source security groups allowed to reach the ALB. | `list(string)` | `[]` | no |
| public_alb_web_acl_arn | WAFv2 Web ACL for the public ALB. | `string` | `null` | no |
| *_alb_access_logs_enabled / *_alb_access_logs_bucket_arn | ALB access logging toggle and existing bucket. | `bool` / `string` | `false` / `null` | no |
| public_nlb_creation_enabled / private_nlb_creation_enabled | Create a shared public / private NLB. | `bool` | `false` | no |
| *_nlb_cross_zone_load_balancing_enabled | NLB cross-zone load balancing. | `bool` | `false` | no |
| *_nlb_security_group_ids | Additional security groups on the NLB. | `list(string)` | `[]` | no |
| public_nlb_elastic_ips_enabled / public_nlb_elastic_ip_allocation_ids | Static Elastic IPs for the public NLB, one allocation per public subnet. | `bool` / `list(string)` | `false` / `[]` | no |
| *_nlb_access_logs_enabled / *_nlb_access_logs_bucket_arn | NLB access logging toggle and existing bucket. | `bool` / `string` | `false` / `null` | no |

## Outputs

All outputs are null when the corresponding add-on is disabled.

| Name | Description |
|------|-------------|
| karpenter_namespace / karpenter_chart_version | Karpenter controller install location and version. |
| karpenter_default_node_pool_release | Helm release name of the default NodePool chart. |
| karpenter_controller_role_arn / karpenter_node_role_arn | Karpenter IAM roles. |
| karpenter_node_instance_profile_name | Instance profile used by the default EC2NodeClass. |
| karpenter_interruption_queue_name | SQS interruption queue name. |
| lb_controller_chart_version / lb_controller_namespace | Load balancer controller install version and location. |
| eso_namespace / eso_chart_version | External Secrets Operator install location and version. |
| eso_role_arn | External Secrets Operator Pod Identity role. |
| eso_secrets_manager_store_name / eso_parameter_store_store_name | `ClusterSecretStore` names workload charts reference. |
| ebs_csi_addon_version / ebs_csi_role_arn | EBS CSI add-on version and Pod Identity role. |
| default_storage_class_name | `gp3` when the default StorageClass is created, otherwise null. |
| statefulset_volume_expansion_enabled | Whether online StatefulSet volume growth is installed. |
| cloudwatch_observability_addon_version / cloudwatch_observability_role_arn | CloudWatch Observability add-on version and Pod Identity role. |
| cloudwatch_application_signals_namespaces | Namespaces Application Signals was asked for. Auto-Monitor stays cluster-wide-off when this is non-empty; annotate exactly these. |
| logs_providers / metrics_providers | The destinations selected, as given. |
| logs_rendering_providers / metrics_rendering_providers | The selected destinations Ravion can read, **in fallback order** (`loki → cloudwatch`, `amp → prometheus → mimir → cloudwatch`). Empty when the signal is off or only ship-only destinations are selected. |
| logs_cloudwatch_log_group | `/ravion/eks/<cluster>`, one stream per pod as `<namespace>/<pod>/<container>` (null unless `cloudwatch` is a logs destination). |
| logs_external_links / metrics_external_links | One `{ provider, name, href_prefix }` per ship-only destination; the caller appends its own query to `href_prefix`. |
| cluster_arn | ARN of the EKS cluster whose stores Ravion Operator queries. |
| prometheus_endpoint | The in-cluster query URL Ravion charts from: Thanos Query, Prometheus itself without S3 history, or the supplied endpoint; Mimir's `/prometheus` API when `mimir` is selected without `prometheus`. Null unless one of them is a metrics destination. |
| mimir_endpoint / mimir_remote_write_endpoint | Mimir's query (`/prometheus`) and push URLs through its gateway, null unless `mimir` is selected. |
| mimir_s3_bucket / mimir_role_arn | Mimir's blocks bucket and its Pod Identity role. |
| prometheus_remote_write_endpoint | Where samples are written to Prometheus, apart from the query URL. |
| prometheus_s3_bucket / prometheus_s3_bucket_arn | The metrics history bucket, null without Thanos storage. |
| thanos_role_arns | The sidecar's, Store Gateway's and Compactor's Pod Identity roles. |
| grafana_cloud_logs_query_url / grafana_cloud_metrics_query_url | Grafana Cloud query base URLs, derived from the push URLs and named in Ravion Operator's proxy allowlist. |
| observability_credentials_secret_name / observability_proxy_credentials | The Secret in Ravion Operator's namespace the agent presents when proxying a query to an external store, and the full `{ endpointPrefix, secretName, kind }` mapping. |
| observability_namespace | Namespace the collectors, the log store, and the vendor credentials live in. |
| otel_logs_collector_role_arn / logs_opensearch_role_arn | The log collector's Pod Identity role: scoped to the Ravion log group, and the role to map into an OpenSearch domain. |
| prometheus_chart_version | Installed prometheus chart version (null unless the module installed one). |
| amp_workspace_id / amp_workspace_arn / amp_region | The AMP workspace this cluster's metrics land in — created, or the one passed in. |
| amp_remote_write_endpoint / amp_query_endpoint | Where the collector writes, and the Prometheus-compatible base URL to query (a Grafana datasource URL as-is). |
| amp_remote_write_role_arn | Collector Pod Identity role, scoped to `aps:RemoteWrite` on that one workspace. |
| metrics_namespace | Namespace the metrics components are installed into. |
| otel_collector_chart_version / kube_state_metrics_chart_version | Installed chart versions for the metrics pipeline. |
| otlp_host | Hostname of the in-cluster OTLP Service, for senders that take host and port separately, or null while traces are off. |
| otlp_grpc_endpoint / otlp_http_endpoint | In-cluster OTLP endpoints workloads send to (`http://host:4317`, `http://host:4318`), or null while traces are off. |
| xray_region | Region traces are written to in AWS X-Ray, or null while `xray` is not a traces provider. |
| traces_providers | The selected trace destinations, empty while traces are off. |
| tempo_endpoint | In-cluster base URL of Tempo's query API, for a Grafana Tempo data source. |
| tempo_namespace / tempo_s3_bucket / tempo_s3_bucket_arn / tempo_role_arn / tempo_chart_version | Where Tempo runs, its trace bucket, its Pod Identity role, and the installed chart version. |
| grafana_url / grafana_target_group_arn | Grafana's URL, null without `grafana_access`, and the target group the chosen ALB forwards it to, null unless it is on a load balancer. |
| grafana_role_arn | Role Amazon Managed Grafana assumes to query the AMP workspace. |
| loki_endpoint | In-cluster base URL of Loki. Reachable only from inside the cluster — it is what Ravion Operator's proxy allowlist names. |
| loki_namespace | Namespace Loki and Alloy are installed into. |
| loki_s3_bucket / loki_s3_bucket_arn | Bucket holding the log chunks and index. |
| loki_role_arn | Loki's Pod Identity role, scoped to read, write, and delete on that bucket alone. |
| log_retention_days | How long logs stay queryable. |
| loki_chart_version / alloy_chart_version | Installed chart versions for the logs pipeline. |
| grafana_namespace / grafana_service | Where the in-cluster Grafana is, for a port-forward. |
| grafana_amp_role_arn | In-cluster Grafana's Pod Identity role for querying AMP. Distinct from `grafana_role_arn`, which is for AMG reaching in from outside. |
| ravion_operator_namespace / ravion_operator_chart_version | Ravion Operator install location and **chart** version (not the running agent version — the control plane owns that). |
| ravion_operator_agent_id | Ravion Operator record id (`opagt_…`). Stable across rotations — correlate agent logs by it. |
| ravion_operator_installation_id | Stable provider-neutral installation ID; same value as ravion_operator_agent_id. |
| ravion_operator_execution_image | Configured image override; empty when using the chart's bundled digest, or null when Operator or Job mode is disabled. |
| ravion_operator_client_id | WorkOS M2M client id the agent authenticates as. Not a secret, and shared by every cluster in the organization. |
| ravion_operator_client_secret_id | WorkOS id of the secret issued to this cluster (not the secret). Identifies which credential a connecting agent presents. |
| ravion_operator_credential_secret_arn | Secrets Manager secret mirroring the credential — an operator recovery copy of what Terraform state holds. |
| public_alb_arn / dns_name / zone_id / arn_suffix / security_group_id / http_listener_arn / https_listener_arn | Shared public ALB attributes for workload target groups, DNS records, and metrics. |
| private_alb_arn / dns_name / zone_id / arn_suffix / security_group_id / http_listener_arn / https_listener_arn | Shared private ALB attributes. |
| ravion_managed_domains_enabled / ravion_cluster_domain_fqdn / ravion_cluster_cert_arn / ravion_cluster_certificate_id / ravion_aws_account_id / ravion_aws_region | Ravion-managed domain state: whether it is on, the cluster wildcard apex, the wildcard certificate's ACM ARN and Ravion id, and the account/region it lives in. |
| public_nlb_arn / dns_name / zone_id / arn_suffix / security_group_id | Shared public NLB attributes. |
| private_nlb_arn / dns_name / zone_id / arn_suffix / security_group_id | Shared private NLB attributes. |

## Notes

- `kube-dns` zone-local routing is a local chart (`charts/coredns-traffic-distribution`) whose Helm hook Jobs run `kubectl patch` against the Service, for the same reason as the other local charts: the Helm provider is the only Kubernetes access this stack has, and Helm cannot adopt a Service the coredns add-on owns. The `post-install`/`post-upgrade` hook writes `spec.trafficDistribution`, the `pre-delete` hook clears it, so `topology_aware_routing_enabled = false` is a real rollback. The Job's Role can `get` and `patch` exactly one Service.
- Karpenter CRDs are managed by the dedicated `karpenter-crd` chart because Helm does not upgrade CRDs bundled inside a chart's `crds/` directory. Both charts are pinned to the same version.
- The default NodePool and EC2NodeClass are delivered as a local chart (`charts/karpenter-resources`) because the Helm provider is the only Kubernetes access this stack has.
- Set `karpenter_spot_warm_min_instances` above zero to add the alpha `spot-warm` static NodePool (Karpenter 1.8+). It creates whole Spot nodes outside the default NodePool CPU limit; the count is a desired floor, not an availability guarantee, and can add EC2/interruption costs.
- Workloads must tolerate and select Spot capacity to use `spot-warm`. Warm-capacity placeholders pinned to `karpenter.sh/nodepool=default` remain independent. Returning the count to zero drains and deletes the static pool through normal owner-reference lifecycle, which can disrupt workloads; validate the transition on a live cluster.
- On destroy, the Helm releases are removed before the AWS-side resources, so Karpenter drains and terminates the nodes it launched while its IAM roles and queue still exist.
- The cluster must have the Pod Identity Agent add-on (the `compute/eks` composite installs it by default); Karpenter's node access entry additionally requires `authentication_mode = API`.
- The load balancer controller's IAM role and Pod Identity association come from the `compute/eks` composite (`aws_load_balancer_controller_pod_identity_creation_enabled`, on by default); this stack only installs the chart, with `region` and `vpcId` set explicitly so it works under restricted IMDS and on Fargate. Its CRDs are read from the selected upstream chart version and upgraded through a separate release using the local `charts/aws-load-balancer-controller-crds` wrapper, because Helm never upgrades a chart's `crds/` directory. Every CRD carries `helm.sh/resource-policy: keep`: disabling or destroying the add-on retains the CRDs and their TargetGroupBindings. After all consumers are removed, retained CRDs can be deleted manually; re-enabling the add-on adopts them again. TargetGroupBindings re-check target health every 2 seconds while a pod waits on its load balancer readiness gate, instead of the controller's 15-second default, so rolling deploys finish as soon as the load balancer reports new pods healthy (chart 3.2.0 or newer).
- For automatic subnet discovery, tag public subnets with `kubernetes.io/role/elb = 1` and private subnets with `kubernetes.io/role/internal-elb = 1`, or specify subnets per Ingress via the `alb.ingress.kubernetes.io/subnets` annotation.
- Unlike Karpenter, the `external-secrets` chart renders its CRDs as ordinary templates (`installCRDs`, default on), so Helm upgrades them and no separate CRD chart is needed. The `ClusterSecretStore`s are a separate local chart (`charts/external-secrets-resources`) that `depends_on` the operator release, because CRD-kind objects cannot be applied before the operator's CRDs exist and its validating webhook is serving.
- The External Secrets Operator's `ClusterSecretStore`s carry no `auth` block. The operator resolves credentials through the AWS SDK default credential chain, which the Pod Identity Agent populates from the association this stack creates — so no static AWS credentials exist anywhere in the cluster, and `serviceAccountRef`-style IRSA config is deliberately absent (it conflicts with Pod Identity).
- The `grafana` Helm chart moved: Grafana Labs deprecated their copy on `grafana.github.io/helm-charts` in January 2026 and handed it to `grafana-community`, which is where this module pulls it from. The `loki` and `alloy` charts did not move and still come from `grafana.github.io/helm-charts`.
- Loki's compactor is what enforces retention, and it is **off** in stock Loki. That is why the module sets `retention_enabled` explicitly and why Loki's IAM role carries `s3:DeleteObject` — a role scoped to read and write only would let the bucket grow forever while looking correctly least-privilege.
- Every Helm chart and container image this module installs is **pinned by a variable with a default**, and the defaults move only in a module release. That includes both pipelines: `otel_collector_chart_version`, `otel_collector_image_tag`, `kube_state_metrics_chart_version`, `loki_chart_version`, `alloy_chart_version`, and `grafana_chart_version`. Overriding one is supported; letting a chart float is not an option the module offers, because a silent upstream bump is an unreviewable change to what runs in a customer's cluster.
- The metrics collector scrapes the kubelet through the **API server proxy**, not each node's port 10250. That is why it needs `nodes/proxy` in its ClusterRole and why it works unchanged on private-endpoint clusters — the only network path it requires is to the Kubernetes API.
- The AMP workspace uses the AWS provider's per-resource `region` argument rather than a second provider configuration, so `amp_region` moves the workspace without any aliased-provider plumbing in consumers.
- Loki is reachable only from inside the cluster, and that is load-bearing rather than incidental: it is what removes the need for an ingress, a certificate, an authentication layer in front of it, and any inbound path into the customer's VPC. The one route in is Ravion Operator's proxy, whose allowlist this module writes.
- Ravion Operator's credential `Secret` is a separate local chart (`charts/operator-credential`) rather than a `kubernetes_secret` resource, for the same reason as the `ClusterSecretStore`s: the Helm provider is the only Kubernetes access this stack has. The credential reaches it through `values` wrapped in `sensitive()`, not through `set_sensitive` — Helm's `--set` parser splits on `,`, `.` and `=`, which silently truncates a client secret containing any of them.
- The Ravion Operator chart deliberately creates no credential `Secret` of its own, and grants Ravion Operator **no RBAC on Secrets at all**. The kubelet reads that object and projects it into the container as a read-only volume, which is what keeps the base ClusterRole free of Secret access.
- The Ravion Operator credential is a Terraform resource (`ravion_operator_credential`), not a provisioner. A `local-exec` curl used to enroll the cluster and treat the Secrets Manager copy as the idempotency anchor, because the plaintext is returned once and a re-run on a fresh runner had to answer "already enrolled?" with no local state. The provider dissolves that problem rather than working around it: create is idempotent-by-replacement — a create for an already-registered cluster ARN mints a new secret and revokes the old one — so **state is the anchor and Secrets Manager is only a mirror**. It also means no `curl` on the runner, no API-token module input, and nothing enrolled during a plan nobody applies.
- `ravion_operator_enabled = false` now **does** revoke the credential, because the destroy runs through the provider. The agent row is retained, disabled, so the cluster's history is not orphaned.
- Both collectors fan out rather than duplicating themselves: several destinations are several exporters (or several `loki.write` blocks) on one pipeline, so the node's log files are read once and the cluster scraped once regardless of how many vendors receive a copy. Vendor agents are deliberately not installed — each would be another DaemonSet with its own RBAC, upgrade cadence, and opinions about labels, and every vendor here accepts what Alloy or the OpenTelemetry Collector already produces.
- The `awscloudwatchlogs` exporter is configured with both a static `log_group_name` and per-record `aws.log.group.names` / `aws.log.stream.names` resource attributes. The attributes are what give one stream per pod; the static value is the floor, so a collector version that ignores them still writes to the right group. Worth re-checking on a collector upgrade.
- `agent.enabled` in the CloudWatch add-on's configuration is the one key here not lifted verbatim from AWS's documented examples; it is how the chart switches the metrics DaemonSet off for a logs-only selection. If the EKS API ever rejects it during schema validation, drop it (the metrics agent then runs beside a logs-only selection) or override the document through `metrics_cloudwatch.addon_configuration_values`.
- There is no ordering concern for the Deployment-kind add-ons here (External Secrets Operator, Karpenter, load balancer controller): this stack deploys against a cluster whose system node group already exists, which is what the `compute/eks` composite's cluster → system node group → Deployment-kind add-on chain guarantees.
