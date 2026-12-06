#!/usr/bin/env bash
#
# Lint + template tests for the Ravion application charts.
#
# No cluster is required: every assertion is made against `helm template`
# output. Requires helm >= 3.14 and yq >= 4.
#
#   ./charts/test.sh              # all charts
#   ./charts/test.sh rvn-eks-web  # one chart
#
# Rendered output is collected into a single YAML array document so that a
# query sees every manifest at once; expressions are therefore written against
# that array (`.[] | select(.kind == "Deployment")`).
#
set -euo pipefail

CHARTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ALL_CHARTS=(rvn-eks-web rvn-eks-worker rvn-eks-cron rvn-aks-web rvn-aks-worker rvn-aks-cron karpenter-resources warm-capacity ebs-storage thanos statefulset-volume-migration temporal-resources clickhouse-cluster clickhouse-secrets)
if [[ $# -gt 0 ]]; then
  CHARTS=("$@")
else
  CHARTS=("${ALL_CHARTS[@]}")
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

PASS=0
FAIL=0

for tool in helm yq; do
  command -v "${tool}" >/dev/null 2>&1 || {
    echo "error: ${tool} is required but not installed" >&2
    exit 1
  }
done

# Where a chart lives. Service charts sit next to this script; the add-ons
# module carries its own charts and they are tested from here too.
chart_path() {
  case "$1" in
    karpenter-resources | warm-capacity | ebs-storage | thanos | statefulset-volume-migration) echo "${CHARTS_DIR}/../compute/eks/addons/charts/$1" ;;
    temporal-resources) echo "${CHARTS_DIR}/../compute/eks/temporal/charts/$1" ;;
    clickhouse-cluster | clickhouse-secrets) echo "${CHARTS_DIR}/../database/clickhouse/charts/$1" ;;
    *) echo "${CHARTS_DIR}/$1" ;;
  esac
}

pass() {
  PASS=$((PASS + 1))
  printf '  ok   %s\n' "$1"
}

fail() {
  FAIL=$((FAIL + 1))
  printf '  FAIL %s\n' "$1"
  printf '         expected: %s\n' "$2"
  printf '         actual:   %s\n' "$3"
}

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "${expected}" == "${actual}" ]]; then
    pass "${desc}"
  else
    fail "${desc}" "${expected}" "${actual}"
  fi
}

# Renders a chart into ${WORK_DIR} as a single array document; echoes the path.
# Usage: render <chart> <label> [helm args...]
render() {
  local chart="$1" label="$2"
  shift 2
  local out="${WORK_DIR}/${chart}-${label}.yaml"
  helm template test-release "$(chart_path "${chart}")" "$@" |
    yq ea '[.] | map(select(. != null))' >"${out}"
  echo "${out}"
}

# Asserts that Helm rejects values for a chart.
expect_template_failure() {
  local chart="$1" desc="$2"
  shift 2
  if helm template test-release "$(chart_path "${chart}")" "$@" >"${WORK_DIR}/expected-failure.out" 2>&1; then
    fail "${desc}" "render rejected the values" "render succeeded"
  else
    pass "${desc}"
  fi
}

# Queries a rendered manifest array. Usage: q <file> <expression>
# Prints an empty string rather than "null" when the path is absent.
q() {
  local file="$1" expr="$2"
  local value
  value="$(yq eval "${expr}" "${file}" | tr -d '\r')"
  [[ "${value}" == "null" ]] && value=""
  echo "${value}"
}

# Number of manifests of a given kind. Usage: count <file> <kind>
count() {
  q "$1" "[.[] | select(.kind == \"$2\")] | length"
}

assert_json_unique_keys() {
  python3 - "$1" <<'PY'
import json
import sys

def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key: {key}")
        result[key] = value
    return result

with open(sys.argv[1], encoding="utf-8") as stream:
    json.load(stream, object_pairs_hook=unique_object)
PY
}

################################################################################
# helm lint — every chart against every ci/*-values.yaml
################################################################################

lint_chart() {
  local chart="$1"
  local schema
  schema="$(chart_path "${chart}")/values.schema.json"
  if [[ -f "${schema}" ]]; then
    if assert_json_unique_keys "${schema}" >"${WORK_DIR}/schema-keys.out" 2>&1; then
      pass "schema ${chart} has no duplicate JSON keys"
    else
      fail "schema ${chart} has no duplicate JSON keys" "unique object keys" "$(cat "${WORK_DIR}/schema-keys.out")"
    fi
  fi
  for values in "$(chart_path "${chart}")"/ci/*-values.yaml; do
    local label
    label="$(basename "${values}")"
    if helm lint "$(chart_path "${chart}")" --values "${values}" >"${WORK_DIR}/lint.out" 2>&1; then
      pass "lint ${chart} (${label})"
    else
      fail "lint ${chart} (${label})" "exit 0" "$(cat "${WORK_DIR}/lint.out")"
    fi
  done
}

################################################################################
# KEDA-backed Spot burst shared by the web and worker charts.
################################################################################

test_spot_burst_chart() {
  local chart="$1"
  local values="${CHARTS_DIR}/${chart}/ci/spot-burst-values.yaml"
  local base_name="test-release-${chart}"
  local spot_name="${base_name}-spot"
  local burst_args=(--values "${values}" --set autoscaling.enabled=true)
  if [[ "${chart}" == "rvn-eks-web" ]]; then
    burst_args+=(--set networkPolicy.enabled=true)
  fi

  local burst
  burst="$(render "${chart}" spot-burst "${burst_args[@]}")"
  local baseline='.[] | select(.kind == "Deployment") | select(.metadata.name == "'"${base_name}"'")'
  local spot='.[] | select(.kind == "Deployment") | select(.metadata.name == "'"${spot_name}"'")'
  local scaled='.[] | select(.kind == "ScaledObject")'

  assert_eq "${chart}: burst mode renders a baseline and Spot Deployment" \
    "2" "$(count "${burst}" Deployment)"
  assert_eq "${chart}: the default minimum keeps initial and upgrade renders at zero" \
    "0" "$(q "$(render "${chart}" spot-upgrade --values "${values}" --is-upgrade)" \
      '.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$"))) | .spec.replicas')"
  assert_eq "${chart}: baseline keeps its stable release name and fixed replica floor" \
    "3" "$(q "${burst}" "${baseline} | .spec.replicas")"
  assert_eq "${chart}: Spot Deployment name ends in -spot" \
    "${spot_name}" "$(q "${burst}" "${spot} | .metadata.name")"
  assert_eq "${chart}: Spot Deployment selector uses a distinct app name" \
    "${chart}-spot" "$(q "${burst}" "${spot} | .spec.selector.matchLabels.\"app.kubernetes.io/name\"")"
  assert_eq "${chart}: Spot Deployment and ScaledObject target names agree" \
    "${spot_name}" "$(q "${burst}" "${scaled} | .spec.scaleTargetRef.name")"
  assert_eq "${chart}: no CPU/memory HPA competes with KEDA" \
    "0" "$(count "${burst}" HorizontalPodAutoscaler)"
  assert_eq "${chart}: one KEDA ScaledObject is rendered" \
    "1" "$(count "${burst}" ScaledObject)"
  assert_eq "${chart}: KEDA may scale the Spot Deployment from zero" \
    "0 8 30 300" \
    "$(q "${burst}" "${scaled} | [.spec.minReplicaCount, .spec.maxReplicaCount, .spec.pollingInterval, .spec.cooldownPeriod] | join(\" \")")"
  local min_replicas min_burst
  for min_replicas in 1 3; do
    min_burst="$(render "${chart}" "min-spot-${min_replicas}" --values "${values}" \
      --set "spotBurst.minReplicas=${min_replicas}")"
    assert_eq "${chart}: configured minimum sets initial Spot Deployment replicas (${min_replicas})" \
      "${min_replicas}" "$(q "${min_burst}" '.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$"))) | .spec.replicas')"
    assert_eq "${chart}: configured minimum sets the KEDA ScaledObject floor (${min_replicas})" \
      "${min_replicas}" "$(q "${min_burst}" '.[] | select(.kind == "ScaledObject") | .spec.minReplicaCount')"
  done
  # Without scale-down policies the HPA removes every excess pod in one step
  # once the stabilization window passes, so a pool at its maximum drops to its
  # minimum while work is still queued. The pool must shrink a few pods at a
  # time instead: at most podsPerPeriod or percentPerPeriod, whichever is fewer.
  local default_window=300
  [[ "${chart}" == "rvn-eks-worker" ]] && default_window=600
  local scale_down="${scaled} | .spec.advanced.horizontalPodAutoscalerConfig.behavior.scaleDown"
  assert_eq "${chart}: KEDA scale-down waits the stabilization window and does not restore replicas" \
    "${default_window} false" \
    "$(q "${burst}" "[(${scale_down} | .stabilizationWindowSeconds), (${scaled} | .spec.advanced.restoreToOriginalReplicaCount)] | join(\" \")")"
  assert_eq "${chart}: KEDA scale-down removes at most 2 pods or 25% per minute, whichever is fewer" \
    "Min Pods:2:60 Percent:25:60" \
    "$(q "${burst}" "${scale_down} | [.selectPolicy] + (.policies | map(.type + \":\" + (.value | tostring) + \":\" + (.periodSeconds | tostring))) | join(\" \")")"
  assert_eq "${chart}: KEDA scale-up keeps the Kubernetes default" \
    "false" "$(q "${burst}" "${scaled} | .spec.advanced.horizontalPodAutoscalerConfig.behavior | has(\"scaleUp\")")"
  assert_eq "${chart}: scale-down window and rate are configurable" \
    "900 Min Pods:5:30 Percent:50:30" \
    "$(q "$(render "${chart}" scale-down-custom \
      --values "${CHARTS_DIR}/${chart}/ci/spot-burst-scale-down-values.yaml")" \
      "${scale_down} | [(.stabilizationWindowSeconds | tostring), .selectPolicy] + (.policies | map(.type + \":\" + (.value | tostring) + \":\" + (.periodSeconds | tostring))) | join(\" \")")"
  expect_template_failure "${chart}" "${chart}: scale-down must remove at least one pod per period" \
    --values "${values}" --set spotBurst.scaleDown.podsPerPeriod=0
  expect_template_failure "${chart}" "${chart}: scale-down percent cannot exceed 100" \
    --values "${values}" --set spotBurst.scaleDown.percentPerPeriod=101
  expect_template_failure "${chart}" "${chart}: scale-down window cannot exceed one hour" \
    --values "${values}" --set spotBurst.scaleDown.stabilizationWindowSeconds=3601
  # Every pod serves a trigger's demand, the On-Demand baseline included, while
  # KEDA sizes only the Spot pool. A Prometheus AverageValue trigger therefore
  # has the baseline's capacity (baselineReplicas * threshold) taken off its
  # query, or the pool runs baselineReplicas pods more than demand needs.
  assert_eq "${chart}: a Prometheus trigger asks only for pods beyond the On-Demand baseline" \
    "prometheus clamp_min((vector(0)) - 3 * 1, 0) 1" \
    "$(q "${burst}" "${scaled} | [.spec.triggers[0].type, .spec.triggers[0].metadata.query, .spec.triggers[0].metadata.threshold] | join(\" \")")"
  local prom_meta='"serverAddress":"http://example.invalid:9090","activationThreshold":"0","ignoreNullValues":"false"'
  local subtracted
  subtracted="$(render "${chart}" subtract-baseline --values "${values}" --set spotBurst.baselineReplicas=2 \
    --set-json "spotBurst.triggers=[{\"type\":\"prometheus\",\"metadata\":{${prom_meta},\"query\":\"  (sum(a) or vector(0))\\n+ (sum(b) or vector(0))  \",\"threshold\":\" 500 \"}},{\"type\":\"prometheus\",\"subtractBaseline\":false,\"metadata\":{${prom_meta},\"query\":\"sum(backlog) or vector(0)\",\"threshold\":\"200\"}},{\"type\":\"prometheus\",\"subtractBaseline\":true,\"metricType\":\"Value\",\"metadata\":{${prom_meta},\"query\":\"sum(c)\",\"threshold\":\"0.5\"}},{\"type\":\"aws-sqs-queue\",\"metadata\":{\"queueURL\":\"https://sqs.us-east-1.amazonaws.com/123456789012/q\",\"queueLength\":\"5\"}}]")"
  assert_eq "${chart}: the baseline count and threshold set the capacity subtracted from a multi-line query" \
    "clamp_min(((sum(a) or vector(0))
+ (sum(b) or vector(0))) - 2 * 500, 0)" \
    "$(q "${subtracted}" "${scaled} | .spec.triggers[0].metadata.query")"
  # PromQL comments run to the end of the line, so the closing parenthesis
  # must start a new line or the comment swallows it and the query is invalid.
  assert_eq "${chart}: a query ending in a PromQL comment keeps its closing parenthesis on a new line" \
    "clamp_min((sum(active_requests) # total demand
) - 3 * 100, 0)" \
    "$(q "$(render "${chart}" subtract-comment --values "${values}" \
      --set-json "spotBurst.triggers=[{\"type\":\"prometheus\",\"metadata\":{${prom_meta},\"query\":\"sum(active_requests) # total demand\",\"threshold\":\"100\"}}]")" \
      "${scaled} | .spec.triggers[0].metadata.query")"
  assert_eq "${chart}: subtractBaseline false keeps a backlog query as written" \
    "sum(backlog) or vector(0)" "$(q "${subtracted}" "${scaled} | .spec.triggers[1].metadata.query")"
  assert_eq "${chart}: a Value metric type is not subtracted" \
    "sum(c)" "$(q "${subtracted}" "${scaled} | .spec.triggers[2].metadata.query")"
  assert_eq "${chart}: other scaler types pass through unchanged" \
    "aws-sqs-queue 5" "$(q "${subtracted}" "${scaled} | .spec.triggers[3] | [.type, .metadata.queueLength] | join(\" \")")"
  assert_eq "${chart}: subtractBaseline never reaches KEDA" \
    "0" "$(q "${subtracted}" "[${scaled} | .spec.triggers[] | select(has(\"subtractBaseline\"))] | length")"
  expect_template_failure "${chart}" "${chart}: a subtracted trigger needs a numeric threshold" \
    --values "${values}" \
    --set-json "spotBurst.triggers=[{\"type\":\"prometheus\",\"metadata\":{${prom_meta},\"query\":\"vector(0)\",\"threshold\":\"1e3\"}}]"
  expect_template_failure "${chart}" "${chart}: a subtracted trigger needs a query" \
    --values "${values}" \
    --set-json "spotBurst.triggers=[{\"type\":\"prometheus\",\"metadata\":{${prom_meta},\"threshold\":\"1\"}}]"
  expect_template_failure "${chart}" "${chart}: subtractBaseline must be a boolean" \
    --values "${values}" \
    --set-json "spotBurst.triggers=[{\"type\":\"prometheus\",\"subtractBaseline\":\"no\",\"metadata\":{${prom_meta},\"query\":\"vector(0)\",\"threshold\":\"1\"}}]"
  local utilization
  utilization="$(render "${chart}" utilization-metric-type --values "${values}" \
    --set-json 'spotBurst.triggers=[{"type":"prometheus","metadata":{"serverAddress":"http://example.invalid:9090","query":"vector(0)","threshold":"1","activationThreshold":"0","ignoreNullValues":"false"},"metricType":"Utilization"}]')"
  assert_eq "${chart}: KEDA Utilization metric type survives schema validation and rendering unsubtracted" \
    "Utilization vector(0)" "$(q "${utilization}" '.[] | select(.kind == "ScaledObject") | .spec.triggers[0] | [.metricType, .metadata.query] | join(" ")')"

  # When KEDA cannot read its metrics (Prometheus down in ravion-prod), the
  # pool must never shrink, and is topped up to a safe floor: the maximum
  # unless a smaller fallback is configured.
  assert_eq "${chart}: an unreadable metric keeps the pool and tops it up to the maximum" \
    "3 8 currentReplicasIfHigher" \
    "$(q "${burst}" "${scaled} | [.spec.fallback.failureThreshold, .spec.fallback.replicas, .spec.fallback.behavior] | join(\" \")")"
  assert_eq "${chart}: a configured fallback floor is used" \
    "4" "$(q "$(render "${chart}" fallback-floor --values "${values}" --set spotBurst.fallback.replicas=4)" "${scaled} | .spec.fallback.replicas")"
  assert_eq "${chart}: a fallback floor above the maximum is capped at it" \
    "8" "$(q "$(render "${chart}" fallback-capped --values "${values}" --set spotBurst.fallback.replicas=50)" "${scaled} | .spec.fallback.replicas")"
  assert_eq "${chart}: fallback can be turned off" \
    "false" "$(q "$(render "${chart}" fallback-off --values "${values}" --set spotBurst.fallback.enabled=false)" "${scaled} | .spec | has(\"fallback\")")"
  # KEDA refuses a fallback on CPU and memory scalers and on Utilization
  # targets, so those keep their behaviour rather than failing the deploy.
  assert_eq "${chart}: no fallback with a Utilization trigger" \
    "false" "$(q "${utilization}" "${scaled} | .spec | has(\"fallback\")")"
  assert_eq "${chart}: no fallback with a CPU trigger" \
    "false" "$(q "$(render "${chart}" fallback-cpu --values "${values}" --set spotBurst.minReplicas=1 \
      --set-json 'spotBurst.triggers=[{"type":"cpu","metadata":{"value":"80"}}]')" "${scaled} | .spec | has(\"fallback\")")"
  assert_eq "${chart}: baseline and Spot pods use the same image" \
    "1" \
    "$(q "${burst}" "[.[] | select(.kind == \"Deployment\") | .spec.template.spec.containers[0].image] | unique | length")"
  assert_eq "${chart}: pod environment is shared across both pools" \
    "1" \
    "$(q "${burst}" "[.[] | select(.kind == \"Deployment\") | .spec.template.spec.containers[0].env] | unique | length")"
  assert_eq "${chart}: both pools use the same ServiceAccount" \
    "test-release-${chart}" \
    "$(q "${burst}" "[.[] | select(.kind == \"Deployment\") | .spec.template.spec.serviceAccountName] | unique | join(\" \")")"
  assert_eq "${chart}: both pool pods carry the EC2 compute annotation" \
    "ec2" \
    "$(q "${burst}" "[.[] | select(.kind == \"Deployment\") | .spec.template.metadata.annotations.\"eks.amazonaws.com/compute-type\"] | unique | join(\" \")")"
  assert_eq "${chart}: custom pod annotations remain present" \
    "retained" \
    "$(q "${burst}" "${baseline} | .spec.template.metadata.annotations.\"example.com/test-annotation\"")"
  assert_eq "${chart}: user pod labels cannot replace reserved identity or pool labels" \
    "rvn-eks-${chart#rvn-eks-} test-release baseline ${chart}-spot test-release spot" \
    "$(q "${burst}" "${baseline} | [.spec.template.metadata.labels.\"app.kubernetes.io/name\", .spec.template.metadata.labels.\"app.kubernetes.io/instance\", .spec.template.metadata.labels.\"ravion.com/spot-burst-pool\"] | join(\" \")") $(q "${burst}" "${spot} | [.spec.template.metadata.labels.\"app.kubernetes.io/name\", .spec.template.metadata.labels.\"app.kubernetes.io/instance\", .spec.template.metadata.labels.\"ravion.com/spot-burst-pool\"] | join(\" \")")"
  assert_eq "${chart}: non-reserved user pod labels remain present" \
    "retained" "$(q "${burst}" "${spot} | .spec.template.metadata.labels.\"example.com/test-label\"")"
  assert_eq "${chart}: baseline spread is scoped to the baseline pool" \
    "baseline" \
    "$(q "${burst}" "${baseline} | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels.\"ravion.com/spot-burst-pool\"")"
  assert_eq "${chart}: Spot spread is scoped to the Spot pool" \
    "spot" \
    "$(q "${burst}" "${spot} | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels.\"ravion.com/spot-burst-pool\"")"
  assert_eq "${chart}: Spot spread selector matches the Spot app name" \
    "${chart}-spot" \
    "$(q "${burst}" "${spot} | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels.\"app.kubernetes.io/name\"")"
  assert_eq "${chart}: each pool gets separate required affinity terms" \
    "4 4" \
    "$(q "${burst}" "${baseline} | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms | length") $(q "${burst}" "${spot} | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms | length")"
  assert_eq "${chart}: On-Demand terms admit managed and Karpenter capacity labels only" \
    "ON_DEMAND on-demand" \
    "$(q "${burst}" "[${baseline} | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[].matchExpressions[] | select(.key == \"eks.amazonaws.com/capacityType\") | .values[0]] | unique | join(\" \")") $(q "${burst}" "[${baseline} | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[].matchExpressions[] | select(.key == \"karpenter.sh/capacity-type\") | .values[0]] | unique | join(\" \")")"
  assert_eq "${chart}: Spot terms admit managed and Karpenter capacity labels only" \
    "SPOT spot" \
    "$(q "${burst}" "[${spot} | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[].matchExpressions[] | select(.key == \"eks.amazonaws.com/capacityType\") | .values[0]] | unique | join(\" \")") $(q "${burst}" "[${spot} | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[].matchExpressions[] | select(.key == \"karpenter.sh/capacity-type\") | .values[0]] | unique | join(\" \")")"
  assert_eq "${chart}: user hardware requirements apply to all expanded terms" \
    "c8a.xlarge test-node" \
    "$(q "${burst}" "[${spot} | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[].matchExpressions[] | select(.key == \"kubernetes.io/instance-type\") | .values[0]] | unique | join(\" \")") $(q "${burst}" "[${spot} | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[].matchFields[] | select(.key == \"metadata.name\") | .values[0]] | unique | join(\" \")")"
  assert_eq "${chart}: preferred node and pod affinities are preserved" \
    "1 example" \
    "$(q "${burst}" "${spot} | .spec.template.spec.affinity.nodeAffinity.preferredDuringSchedulingIgnoredDuringExecution | length") $(q "${burst}" "${spot} | .spec.template.spec.affinity.podAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].podAffinityTerm.labelSelector.matchLabels.app")"
  assert_eq "${chart}: PDB is baseline-only and uses the fixed baseline floor" \
    "1 rvn-eks-${chart#rvn-eks-} test-release" \
    "$(count "${burst}" PodDisruptionBudget) $(q "${burst}" '.[] | select(.kind == "PodDisruptionBudget") | [.spec.selector.matchLabels."app.kubernetes.io/name", .spec.selector.matchLabels."app.kubernetes.io/instance"] | join(" ")')"
  assert_eq "${chart}: no Spot pool label is added to the baseline-only PDB" \
    "" "$(q "${burst}" '.[] | select(.kind == "PodDisruptionBudget") | .spec.selector.matchLabels."ravion.com/spot-burst-pool"')"

  local explicit_spread
  explicit_spread="$(render "${chart}" explicit-spot-spread --values "${values}" \
    --set-json 'topologySpreadConstraints=[{"maxSkew":2,"topologyKey":"kubernetes.io/hostname","whenUnsatisfiable":"ScheduleAnyway","labelSelector":{"matchLabels":{"custom":"value"}}}]')"
  assert_eq "${chart}: explicit user spread selectors are not rewritten" \
    "value" "$(q "${explicit_spread}" "${spot} | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels.custom")"
  assert_eq "${chart}: explicit spread is not silently made pool-specific" \
    "" "$(q "${explicit_spread}" "${spot} | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels.\"ravion.com/spot-burst-pool\"")"

  local disabled long_name long_first long_second override_case
  disabled="$(render "${chart}" disabled-stale-values --values "${values}" \
    --set spotBurst.enabled=false --set spotBurst.baselineReplicas=7 \
    --set spotBurst.minReplicas=9 --set spotBurst.maxReplicas=8 --set autoscaling.enabled=true)"
  assert_eq "${chart}: disabled burst ignores stale settings and restores ordinary HPA" \
    "1 1 0" \
    "$(count "${disabled}" Deployment) $(count "${disabled}" HorizontalPodAutoscaler) $(count "${disabled}" ScaledObject)"
  assert_eq "${chart}: inactive burst baseline stays under ordinary autoscaling" \
    "" "$(q "${disabled}" '.[] | select(.kind == "Deployment") | .spec.replicas')"

  long_name="spot-burst-fullname-override-that-is-longer-than-sixty-three-characters"
  long_first="$(render "${chart}" long-spot-name --values "${values}" --set "nameOverride=${long_name}")"
  long_second="$(render "${chart}" long-spot-name-repeat --values "${values}" --set "nameOverride=${long_name}")"
  local long_baseline_name hashed_spot_name
  long_baseline_name="$(q "${long_first}" '.[] | select(.kind == "Deployment") | select((.metadata.name | test("-spot$")) | not) | .metadata.name')"
  hashed_spot_name="$(q "${long_first}" '.[] | select(.kind == "Deployment") | select(.metadata.name | test("-spot$")) | .metadata.name')"
  assert_eq "${chart}: long Spot Deployment names fit the Kubernetes 63-character limit" \
    "63" "${#hashed_spot_name}"
  assert_eq "${chart}: long Spot name retains the -spot suffix" \
    "true" "$([[ "${hashed_spot_name}" == *-spot ]] && echo true || echo false)"
  if [[ "${hashed_spot_name}" =~ -[a-f0-9]{8}-spot$ ]]; then
    pass "${chart}: long Spot name includes a deterministic hash"
  else
    fail "${chart}: long Spot name includes a deterministic hash" "8 lowercase hex digits before -spot" "${hashed_spot_name}"
  fi
  assert_eq "${chart}: long-name Spot hashes are deterministic" \
    "${hashed_spot_name}" "$(q "${long_second}" '.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$"))) | .metadata.name')"
  if [[ "${long_baseline_name}" == "${hashed_spot_name}" ]]; then
    fail "${chart}: long Spot and baseline names remain distinct" "different names" "${long_baseline_name}"
  else
    pass "${chart}: long Spot and baseline names remain distinct"
  fi
  local long_baseline_selector long_spot_selector
  long_baseline_selector="$(q "${long_first}" '.[] | select(.kind == "Deployment") | select((.metadata.name | test("-spot$")) | not) | .spec.selector.matchLabels."app.kubernetes.io/name"')"
  long_spot_selector="$(q "${long_first}" '.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$"))) | .spec.selector.matchLabels."app.kubernetes.io/name"')"
  if [[ ${#long_spot_selector} -le 63 ]]; then
    pass "${chart}: long Spot selector name fits the Kubernetes 63-character limit"
  else
    fail "${chart}: long Spot selector name fits the Kubernetes 63-character limit" "at most 63" "${#long_spot_selector}"
  fi
  if [[ "${long_spot_selector}" =~ -[a-f0-9]{8}-spot$ ]]; then
    pass "${chart}: long Spot selector retains its deterministic hash"
  else
    fail "${chart}: long Spot selector retains its deterministic hash" "8 lowercase hex digits before -spot" "${long_spot_selector}"
  fi
  assert_eq "${chart}: long baseline selector matches its pod label" \
    "${long_baseline_selector}" "$(q "${long_first}" '.[] | select(.kind == "Deployment") | select((.metadata.name | test("-spot$")) | not) | .spec.template.metadata.labels."app.kubernetes.io/name"')"
  assert_eq "${chart}: long Spot selector matches its pod label and spread selector" \
    "${long_spot_selector} ${long_spot_selector}" "$(q "${long_first}" '.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$"))) | .spec.template.metadata.labels."app.kubernetes.io/name"') $(q "${long_first}" '.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$"))) | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels."app.kubernetes.io/name"')"
  assert_eq "${chart}: long Spot selector is distinct from the baseline selector" \
    "true" "$([[ "${long_baseline_selector}" != "${long_spot_selector}" ]] && echo true || echo false)"
  assert_eq "${chart}: long Spot selector hash is deterministic" \
    "${long_spot_selector}" "$(q "${long_second}" '.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$"))) | .spec.selector.matchLabels."app.kubernetes.io/name"')"

  override_case="$(render "${chart}" selector-name-override --values "${values}" \
    --set fullnameOverride=api --set nameOverride=api-spot)"
  local override_baseline='.[] | select(.kind == "Deployment" and .metadata.name == "api")'
  local override_spot='.[] | select(.kind == "Deployment" and .metadata.name == "api-spot")'
  assert_eq "${chart}: fullname/name override baseline selector remains stable" \
    "api-spot" "$(q "${override_case}" "${override_baseline} | .spec.selector.matchLabels.\"app.kubernetes.io/name\"")"
  assert_eq "${chart}: fullname/name override baseline pod matches its selector" \
    "api-spot" "$(q "${override_case}" "${override_baseline} | .spec.template.metadata.labels.\"app.kubernetes.io/name\"")"
  assert_eq "${chart}: fullname/name override Spot selector derives from baseline name" \
    "api-spot-spot" "$(q "${override_case}" "${override_spot} | .spec.selector.matchLabels.\"app.kubernetes.io/name\"")"
  assert_eq "${chart}: fullname/name override Spot selector matches pod and spread selectors" \
    "api-spot-spot api-spot-spot" "$(q "${override_case}" "${override_spot} | .spec.template.metadata.labels.\"app.kubernetes.io/name\"") $(q "${override_case}" "${override_spot} | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels.\"app.kubernetes.io/name\"")"

  expect_template_failure "${chart}" "${chart}: Spot minimum cannot exceed Spot maximum" \
    --values "${values}" --set spotBurst.minReplicas=9 --set spotBurst.maxReplicas=8

  local replica_floor_chart="${WORK_DIR}/${chart}-replica-floor"
  local replica_floor_output="${WORK_DIR}/${chart}-replica-floor.yaml"
  cp -R "$(chart_path "${chart}")" "${replica_floor_chart}"
  cat >"${replica_floor_chart}/templates/replica-floor-test.yaml" <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: spot-replica-floor-test
data:
  replicas: {{ include "${chart}.spotReplicasAtMinimum" (dict "minimum" .Values.spotBurst.minReplicas "replicas" .Values.replicaCount) | quote }}
EOF
  helm template test-release "${replica_floor_chart}" --values "${values}" \
    --set spotBurst.minReplicas=3 --set replicaCount=10 |
    yq ea '[.] | map(select(. != null))' >"${replica_floor_output}"
  assert_eq "${chart}: owned live replicas above max are preserved for autoscaler reconciliation" \
    "10" "$(q "${replica_floor_output}" '.[] | select(.kind == "ConfigMap") | .data.replicas')"
  helm template test-release "${replica_floor_chart}" --values "${values}" \
    --set spotBurst.minReplicas=3 --set replicaCount=1 |
    yq ea '[.] | map(select(. != null))' >"${replica_floor_output}"
  assert_eq "${chart}: owned live replicas below minimum are raised to the configured floor" \
    "3" "$(q "${replica_floor_output}" '.[] | select(.kind == "ConfigMap") | .data.replicas')"

  local cpu_with_minimum
  cpu_with_minimum="$(render "${chart}" cpu-trigger-with-minimum --values "${values}" \
    --set spotBurst.minReplicas=1 \
    --set-json 'spotBurst.triggers=[{"type":"cpu","metadata":{"value":"80"}}]')"
  assert_eq "${chart}: CPU trigger is allowed when the Spot minimum is nonzero" \
    "1 1 cpu" \
    "$(q "${cpu_with_minimum}" '.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$"))) | .spec.replicas') $(q "${cpu_with_minimum}" '.[] | select(.kind == "ScaledObject") | .spec.minReplicaCount') $(q "${cpu_with_minimum}" '.[] | select(.kind == "ScaledObject") | .spec.triggers[0].type')"

  expect_template_failure "${chart}" "${chart}: burst requires at least one external trigger" \
    --values "${values}" --set-json 'spotBurst.triggers=[]'
  expect_template_failure "${chart}" "${chart}: CPU-only trigger cannot wake a zero-replica Deployment" \
    --values "${values}" --set-json 'spotBurst.triggers=[{"type":"cpu","metadata":{"value":"80"}}]'
  expect_template_failure "${chart}" "${chart}: CPU and memory triggers alone cannot wake a zero-replica Deployment" \
    --values "${values}" --set-json 'spotBurst.triggers=[{"type":"cpu","metadata":{"value":"80"}},{"type":"memory","metadata":{"value":"80"}}]'
  expect_template_failure "${chart}" "${chart}: baseline replicas must be at least one" \
    --values "${values}" --set spotBurst.baselineReplicas=0
  expect_template_failure "${chart}" "${chart}: trigger metadata values must be strings" \
    --values "${values}" --set-json 'spotBurst.triggers=[{"type":"prometheus","metadata":{"threshold":1}}]'
  expect_template_failure "${chart}" "${chart}: unsupported TriggerAuthentication kind is rejected" \
    --values "${values}" --set-json 'spotBurst.triggers=[{"type":"prometheus","metadata":{"threshold":"1"},"authenticationRef":{"name":"test-auth","kind":"Other"}}]'
  if helm template test-release "$(chart_path "${chart}")" --values "${values}" \
    --set spotBurst.kedaEnabled=false >"${WORK_DIR}/missing-keda.out" 2>&1; then
    fail "${chart}: burst requires KEDA add-on" "clear prerequisite error" "render succeeded"
  elif [[ "$(<"${WORK_DIR}/missing-keda.out")" == *"requires KEDA to be installed by rvn-eks-addons"* ]]; then
    pass "${chart}: burst requires KEDA add-on"
  else
    fail "${chart}: burst requires KEDA add-on" "clear prerequisite error" "$(cat "${WORK_DIR}/missing-keda.out")"
  fi
}

################################################################################
# rvn-eks-web
################################################################################

test_rvn_eks_web() {
  local chart=rvn-eks-web
  local default full
  default="$(render "${chart}" default --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml")"
  full="$(render "${chart}" full --values "${CHARTS_DIR}/${chart}/ci/full-values.yaml")"

  local dep='.[] | select(.kind == "Deployment")'
  local ctr="${dep} | .spec.template.spec.containers[0]"
  local sa='.[] | select(.kind == "ServiceAccount")'
  local tgb0='.[] | select(.kind == "TargetGroupBinding") | select(.metadata.name == "test-release-rvn-eks-web-0")'
  local hpa='.[] | select(.kind == "HorizontalPodAutoscaler")'

  # --- container-only happy path: image, port, probes, resources, env -------
  assert_eq "web: image maps repository:tag" \
    "123456789012.dkr.ecr.us-east-1.amazonaws.com/demo-web:v1.2.3" \
    "$(q "${default}" "${ctr} | .image")"
  assert_eq "web: containerPort maps to the http port" \
    "3000" "$(q "${default}" "${ctr} | .ports[0].containerPort")"
  assert_eq "web: container port is named http" \
    "http" "$(q "${default}" "${ctr} | .ports[0].name")"
  assert_eq "web: liveness probe uses the configured path" \
    "/healthz" "$(q "${default}" "${ctr} | .livenessProbe.httpGet.path")"
  assert_eq "web: readiness probe defaults its port to the http port" \
    "http" "$(q "${default}" "${ctr} | .readinessProbe.httpGet.port")"
  assert_eq "web: probe timings come from values" \
    "10 10 5 3" \
    "$(q "${default}" "${ctr} | .livenessProbe | [.initialDelaySeconds, .periodSeconds, .timeoutSeconds, .failureThreshold] | join(\" \")")"
  assert_eq "web: readiness defaults to every second with about 30 seconds of failure tolerance" \
    "0 1 5 30" \
    "$(q "${default}" "${ctr} | .readinessProbe | [.initialDelaySeconds, .periodSeconds, .timeoutSeconds, .failureThreshold] | join(\" \")")"
  local fast_rollout
  fast_rollout="$(render "${chart}" fast-rollout --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set probes.readiness.initialDelaySeconds=0 --set probes.readiness.periodSeconds=1)"
  assert_eq "web: fast rollout readiness and surge settings render exactly" \
    "0 1 100% 0" \
    "$(q "${fast_rollout}" "${ctr} | .readinessProbe.initialDelaySeconds") $(q "${fast_rollout}" "${ctr} | .readinessProbe.periodSeconds") $(q "${fast_rollout}" "${dep} | .spec.strategy.rollingUpdate.maxSurge") $(q "${fast_rollout}" "${dep} | .spec.strategy.rollingUpdate.maxUnavailable")"
  assert_eq "web: startup probe is off by default" \
    "" "$(q "${default}" "${ctr} | .startupProbe")"
  assert_eq "web: startup probe renders when enabled" \
    "/startup" "$(q "${full}" "${ctr} | .startupProbe.httpGet.path")"
  assert_eq "web: resource requests are rendered" \
    "100m" "$(q "${default}" "${ctr} | .resources.requests.cpu")"
  assert_eq "web: resource limits are rendered" \
    "512Mi" "$(q "${default}" "${ctr} | .resources.limits.memory")"
  assert_eq "web: plain env entries are mapped in order" \
    "LOG_LEVEL PORT" "$(q "${default}" "[${ctr} | .env[].name] | join(\" \")")"
  assert_eq "web: plain env values are rendered as strings" \
    "info" "$(q "${default}" "${ctr} | .env[0].value")"
  assert_eq "web: command and args are passed through" \
    "/bin/app serve --port=3000" \
    "$(q "${full}" "${ctr} | ((.command + .args) | join(\" \"))")"
  assert_eq "web: a ClusterIP Service is rendered" \
    "ClusterIP" "$(q "${default}" '.[] | select(.kind == "Service") | .spec.type')"
  assert_eq "web: Service targets the named container port" \
    "http" "$(q "${default}" '.[] | select(.kind == "Service") | .spec.ports[0].targetPort')"
  assert_eq "web: two replicas by default, so one pod stopping is never an outage" \
    "2" "$(q "${default}" "${dep} | .spec.replicas")"

  # --- ServiceAccount / Pod Identity ---------------------------------------
  assert_eq "web: ServiceAccount name defaults to the fullname" \
    "test-release-rvn-eks-web" "$(q "${default}" "${sa} | .metadata.name")"
  assert_eq "web: pod uses the chart's ServiceAccount" \
    "test-release-rvn-eks-web" \
    "$(q "${default}" "${dep} | .spec.template.spec.serviceAccountName")"
  assert_eq "web: no IRSA role-arn annotation (Pod Identity binds by name)" \
    "" "$(q "${default}" "${sa} | .metadata.annotations.\"eks.amazonaws.com/role-arn\"")"
  assert_eq "web: serviceAccount.name overrides the default" \
    "demo-web" "$(q "${full}" "${sa} | .metadata.name")"
  assert_eq "web: pod uses the overridden ServiceAccount name" \
    "demo-web" "$(q "${full}" "${dep} | .spec.template.spec.serviceAccountName")"

  # --- image digest wins over tag ------------------------------------------
  assert_eq "web: digest pins the image instead of a tag" \
    "123456789012.dkr.ecr.us-east-1.amazonaws.com/demo-web@sha256:0000000000000000000000000000000000000000000000000000000000000000" \
    "$(q "${full}" "${ctr} | .image")"

  # --- no Ingress, ever ----------------------------------------------------
  assert_eq "web: never renders an Ingress (Terraform owns the listener rule)" \
    "0" "$(count "${full}" Ingress)"

  # --- TargetGroupBinding present iff a target group ARN is supplied -------
  assert_eq "web: no TargetGroupBinding when targetGroupArns is empty" \
    "0" "$(count "${default}" TargetGroupBinding)"
  assert_eq "web: one TargetGroupBinding per supplied ARN" \
    "2" "$(count "${full}" TargetGroupBinding)"
  assert_eq "web: TargetGroupBinding carries the supplied ARN" \
    "arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/demo-web-tg-1/abc123" \
    "$(q "${full}" "${tgb0} | .spec.targetGroupARN")"
  assert_eq "web: TargetGroupBinding points at the chart's Service and port" \
    "test-release-rvn-eks-web 80" \
    "$(q "${full}" "${tgb0} | [.spec.serviceRef.name, .spec.serviceRef.port] | join(\" \")")"
  assert_eq "web: TargetGroupBinding targets pod IPs" \
    "ip" "$(q "${full}" "${tgb0} | .spec.targetType")"

  # --- HPA toggling ---------------------------------------------------------
  assert_eq "web: no HPA by default" \
    "0" "$(count "${default}" HorizontalPodAutoscaler)"
  assert_eq "web: HPA rendered when autoscaling.enabled" \
    "1" "$(count "${full}" HorizontalPodAutoscaler)"
  assert_eq "web: HPA min/max come from values" \
    "2 20" "$(q "${full}" "${hpa} | [.spec.minReplicas, .spec.maxReplicas] | join(\" \")")"
  assert_eq "web: HPA carries both cpu and memory metrics when set" \
    "cpu memory" "$(q "${full}" "${hpa} | [.spec.metrics[].resource.name] | join(\" \")")"
  assert_eq "web: HPA targets the chart's Deployment" \
    "Deployment test-release-rvn-eks-web" \
    "$(q "${full}" "${hpa} | [.spec.scaleTargetRef.kind, .spec.scaleTargetRef.name] | join(\" \")")"
  assert_eq "web: Deployment omits replicas when the HPA owns scale" \
    "" "$(q "${full}" "${dep} | .spec.replicas")"

  # --- zone-local routing (on by default) -----------------------------------
  local svc='.[] | select(.kind == "Service")'
  local tsc="${dep} | .spec.template.spec.topologySpreadConstraints"
  assert_eq "web: Service prefers same-zone endpoints by default" \
    "PreferClose" "$(q "${default}" "${svc} | .spec.trafficDistribution")"
  assert_eq "web: default zone spread constraint is rendered" \
    "1 topology.kubernetes.io/zone ScheduleAnyway" \
    "$(q "${default}" "${tsc}[0] | [.maxSkew, .topologyKey, .whenUnsatisfiable] | join(\" \")")"
  assert_eq "web: default zone spread selects this chart's pods" \
    "rvn-eks-web test-release" \
    "$(q "${default}" "${tsc}[0].labelSelector.matchLabels | [.\"app.kubernetes.io/name\", .\"app.kubernetes.io/instance\"] | join(\" \")")"
  assert_eq "web: default node spread keeps replicas off a single node" \
    "1 kubernetes.io/hostname ScheduleAnyway" \
    "$(q "${default}" "${tsc}[1] | [.maxSkew, .topologyKey, .whenUnsatisfiable] | join(\" \")")"
  assert_eq "web: explicit topologySpreadConstraints replace the default" \
    "1 kubernetes.io/hostname" \
    "$(q "${full}" "${tsc} | [length, .[0].topologyKey] | join(\" \")")"
  local zone_off
  zone_off="$(render "${chart}" zone-off --values "${CHARTS_DIR}/${chart}/ci/zone-routing-off-values.yaml")"
  assert_eq "web: trafficDistribution is omitted when set to empty" \
    "" "$(q "${zone_off}" "${svc} | .spec.trafficDistribution")"
  assert_eq "web: no spread constraint when topologySpread is disabled" \
    "" "$(q "${zone_off}" "${tsc}")"

  test_secrets_contract "${chart}" "${full}" "${default}" Deployment

  # --- single-provider secrets: no reference to the unused store ------------
  local ssm_only
  ssm_only="$(render "${chart}" ssm-only --values "${CHARTS_DIR}/${chart}/ci/parameter-store-only-values.yaml")"
  local es='.[] | select(.kind == "ExternalSecret")'
  assert_eq "web: parameterStore-only secrets default the store to the SSM store" \
    "ravion-aws-parameter-store ClusterSecretStore" \
    "$(q "${ssm_only}" "${es} | [.spec.secretStoreRef.name, .spec.secretStoreRef.kind] | join(\" \")")"
  assert_eq "web: parameterStore-only secrets need no per-entry override" \
    "0" "$(q "${ssm_only}" "[${es} | .spec.data[] | select(has(\"sourceRef\"))] | length")"
  assert_eq "web: parameterStore-only secrets never name the Secrets Manager store" \
    "0" "$(q "${ssm_only}" "[${es} | .. | select(. == \"ravion-aws\")] | length")"
  assert_eq "web: every parameterStore secret still lands as env" \
    "FEATURE_FLAGS RATE_LIMIT" \
    "$(q "${ssm_only}" "[${ctr} | .env[] | select(.valueFrom.secretKeyRef != null) | .name] | join(\" \")")"

  # --- ingress allow-list ----------------------------------------------------
  local np='.[] | select(.kind == "NetworkPolicy")'
  assert_eq "web: no NetworkPolicy renders by default" \
    "0" "$(count "${default}" NetworkPolicy)"
  assert_eq "web: an enabled allow-list renders one NetworkPolicy" \
    "1" "$(count "${full}" NetworkPolicy)"
  assert_eq "web: the NetworkPolicy selects this release's pods" \
    "test-release" "$(q "${full}" "${np} | .spec.podSelector.matchLabels[\"app.kubernetes.io/instance\"]")"
  assert_eq "web: only ingress is restricted, egress stays open" \
    "Ingress" "$(q "${full}" "${np} | .spec.policyTypes | join(\",\")")"
  assert_eq "web: allowed releases become same-namespace pod selectors" \
    "api,worker" "$(q "${full}" "${np} | [.spec.ingress[0].from[] | select(.podSelector) | .podSelector.matchLabels[\"app.kubernetes.io/instance\"]] | join(\",\")")"
  assert_eq "web: allowed namespaces become namespace selectors" \
    "monitoring" "$(q "${full}" "${np} | [.spec.ingress[0].from[] | select(.namespaceSelector) | .namespaceSelector.matchLabels[\"kubernetes.io/metadata.name\"]] | join(\",\")")"
  assert_eq "web: load balancer CIDRs become ipBlocks" \
    "10.0.0.0/20,10.0.16.0/20" "$(q "${full}" "${np} | [.spec.ingress[0].from[] | select(.ipBlock) | .ipBlock.cidr] | join(\",\")")"
  assert_eq "web: the allow-list opens only the container port" \
    "3000" "$(q "${full}" "${np} | .spec.ingress[0].ports[0].port")"

  # --- graceful shutdown: grace period, preStop sleep, readiness gates, PDB --
  local pdb='.[] | select(.kind == "PodDisruptionBudget")'
  assert_eq "web: grace period defaults to 30s" \
    "30" "$(q "${default}" "${dep} | .spec.template.spec.terminationGracePeriodSeconds")"
  assert_eq "web: grace period comes from values" \
    "120" "$(q "${full}" "${dep} | .spec.template.spec.terminationGracePeriodSeconds")"
  assert_eq "web: a 10s preStop sleep by default" \
    "10" "$(q "${default}" "${ctr} | .lifecycle.preStop.sleep.seconds")"
  assert_eq "web: preStopSleepSeconds 0 renders no hook" \
    "" "$(q "$(render "${chart}" no-prestop --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set lifecycle.preStopSleepSeconds=0)" "${ctr} | .lifecycle")"
  assert_eq "web: preStopSleepSeconds renders the native preStop sleep action" \
    "15" "$(q "${full}" "${ctr} | .lifecycle.preStop.sleep.seconds")"
  assert_eq "web: no readiness gates without a target group" \
    "" "$(q "${default}" "${dep} | .spec.template.spec.readinessGates")"
  assert_eq "web: one load balancer readiness gate per TargetGroupBinding" \
    "target-health.elbv2.k8s.aws/test-release-rvn-eks-web-0 target-health.elbv2.k8s.aws/test-release-rvn-eks-web-1" \
    "$(q "${full}" "[${dep} | .spec.template.spec.readinessGates[].conditionType] | join(\" \")")"
  assert_eq "web: readiness gates name the rendered TargetGroupBindings" \
    "test-release-rvn-eks-web-0 test-release-rvn-eks-web-1" \
    "$(q "${full}" "[.[] | select(.kind == \"TargetGroupBinding\") | .metadata.name] | join(\" \")")"
  assert_eq "web: a PodDisruptionBudget by default" \
    "1" "$(count "${default}" PodDisruptionBudget)"
  assert_eq "web: PodDisruptionBudget rendered when enabled above the replica floor" \
    "1" "$(count "${full}" PodDisruptionBudget)"
  assert_eq "web: PodDisruptionBudget keeps minAvailable and lets unhealthy pods go" \
    "1 AlwaysAllow" "$(q "${full}" "${pdb} | [.spec.minAvailable, .spec.unhealthyPodEvictionPolicy] | join(\" \")")"
  assert_eq "web: PodDisruptionBudget selects this release's pods" \
    "rvn-eks-web test-release" \
    "$(q "${full}" "${pdb} | .spec.selector.matchLabels | [.\"app.kubernetes.io/name\", .\"app.kubernetes.io/instance\"] | join(\" \")")"
  local single
  single="$(render "${chart}" pdb-single --values "${CHARTS_DIR}/${chart}/ci/pdb-single-replica-values.yaml")"
  assert_eq "web: PodDisruptionBudget skipped when it would block every drain" \
    "0" "$(count "${single}" PodDisruptionBudget)"
  assert_eq "web: a load balancer readiness gate by default when a target group is bound" \
    "target-health.elbv2.k8s.aws/test-release-rvn-eks-web-0" \
    "$(q "${single}" "[${dep} | .spec.template.spec.readinessGates[].conditionType] | join(\" \")")"
  assert_eq "web: podReadinessGate false renders no gate" \
    "" "$(q "$(render "${chart}" no-gate --values "${CHARTS_DIR}/${chart}/ci/pdb-single-replica-values.yaml" --set targetGroupBinding.podReadinessGate=false)" "${dep} | .spec.template.spec.readinessGates")"
  if helm template test-release "$(chart_path "${chart}")" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" \
    --set lifecycle.preStopSleepSeconds=30 >/dev/null 2>"${WORK_DIR}/prestop.err"; then
    fail "web: preStop sleep >= grace period fails the render" "render error" "render succeeded"
  else
    assert_eq "web: preStop sleep >= grace period fails the render" \
      "1" "$(grep -c 'must be less than terminationGracePeriodSeconds' "${WORK_DIR}/prestop.err")"
  fi
  assert_eq "web: preStop sleep is skipped on Kubernetes < 1.30, which lacks the sleep action" \
    "" "$(q "$(render "${chart}" old-kube --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --kube-version 1.29.0)" "${ctr} | .lifecycle")"

  local deny_all
  deny_all="$(render "${chart}" deny-all --values "${CHARTS_DIR}/${chart}/ci/network-policy-deny-all-values.yaml")"
  assert_eq "web: an allow-list with no sources still renders a policy" \
    "1" "$(count "${deny_all}" NetworkPolicy)"
  assert_eq "web: an allow-list with no sources denies every ingress peer" \
    "0" "$(q "${deny_all}" "${np} | .spec.ingress | length")"

  test_spot_burst_chart rvn-eks-web
  local spot_burst
  spot_burst="$(render "${chart}" spot-burst-service --values "${CHARTS_DIR}/${chart}/ci/spot-burst-values.yaml" \
    --set networkPolicy.enabled=true)"
  assert_eq "web: shared Service selects both release pools by instance label only" \
    "app.kubernetes.io/instance" \
    "$(q "${spot_burst}" '.[] | select(.kind == "Service") | .spec.selector | keys | join(" ")')"
  assert_eq "web: shared NetworkPolicy selects both release pools by instance label only" \
    "app.kubernetes.io/instance" \
    "$(q "${spot_burst}" '.[] | select(.kind == "NetworkPolicy") | .spec.podSelector.matchLabels | keys | join(" ")')"
  assert_eq "web: both pools retain the same TargetGroupBinding readiness gate" \
    "target-health.elbv2.k8s.aws/test-release-rvn-eks-web-0" \
    "$(q "${spot_burst}" '[.[] | select(.kind == "Deployment") | .spec.template.spec.readinessGates[].conditionType] | unique | join(" ")')"
}

################################################################################
# rvn-eks-worker
################################################################################

test_rvn_eks_worker() {
  local chart=rvn-eks-worker
  local fast_rollout
  fast_rollout="$(render "${chart}" fast-rollout --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set replicaCount=2)"
  assert_eq "worker: full replacement surge preserves zero-unavailable rollout" \
    "2 100% 0" \
    "$(q "${fast_rollout}" '.[] | select(.kind == "Deployment") | .spec | "\(.replicas) \(.strategy.rollingUpdate.maxSurge) \(.strategy.rollingUpdate.maxUnavailable)"')"
  local default full
  default="$(render "${chart}" default --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml")"
  full="$(render "${chart}" full --values "${CHARTS_DIR}/${chart}/ci/full-values.yaml")"

  local dep='.[] | select(.kind == "Deployment")'
  local ctr="${dep} | .spec.template.spec.containers[0]"

  assert_eq "worker: image maps repository:tag" \
    "123456789012.dkr.ecr.us-east-1.amazonaws.com/demo-worker:v1.2.3" \
    "$(q "${default}" "${ctr} | .image")"
  assert_eq "worker: args are passed through" \
    "worker --queue=default" "$(q "${default}" "${ctr} | .args | join(\" \")")"
  assert_eq "worker: env is mapped" \
    "QUEUE" "$(q "${default}" "[${ctr} | .env[].name] | join(\" \")")"
  assert_eq "worker: resources are rendered" \
    "256Mi" "$(q "${default}" "${ctr} | .resources.requests.memory")"
  assert_eq "worker: replicas come from replicaCount when autoscaling is off" \
    "1" "$(q "${default}" "${dep} | .spec.replicas")"
  assert_eq "worker: ServiceAccount name defaults to the fullname" \
    "test-release-rvn-eks-worker" \
    "$(q "${default}" '.[] | select(.kind == "ServiceAccount") | .metadata.name')"

  # --- no load-balancer surface --------------------------------------------
  assert_eq "worker: renders no Service" "0" "$(count "${full}" Service)"
  assert_eq "worker: renders no Ingress" "0" "$(count "${full}" Ingress)"
  assert_eq "worker: renders no TargetGroupBinding" \
    "0" "$(count "${full}" TargetGroupBinding)"
  assert_eq "worker: container declares no ports" \
    "" "$(q "${full}" "${ctr} | .ports")"
  assert_eq "worker: container declares no probes" \
    "" "$(q "${full}" "${ctr} | [.livenessProbe, .readinessProbe, .startupProbe] | map(select(. != null)) | .[]")"

  # --- rollout safety ---------------------------------------------------------
  # Without probes a pod counts as Ready the moment its container is running,
  # so a worker that crashes a second after starting still counted as
  # available, and a zero-unavailable rollout removed every old pod.
  # minReadySeconds makes a new pod stay up before it replaces an old one.
  assert_eq "worker: new pods must stay ready 10s before they count as available" \
    "10" "$(q "${default}" "${dep} | .spec.minReadySeconds")"
  local min_ready
  min_ready="$(render "${chart}" min-ready --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set minReadySeconds=45)"
  assert_eq "worker: minReadySeconds is configurable" \
    "45" "$(q "${min_ready}" "${dep} | .spec.minReadySeconds")"
  local min_ready_off
  min_ready_off="$(render "${chart}" min-ready-off --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set minReadySeconds=0)"
  assert_eq "worker: minReadySeconds 0 is rendered, not dropped" \
    "0" "$(q "${min_ready_off}" "${dep} | .spec.minReadySeconds")"
  # Kubernetes requires progressDeadlineSeconds (default 600, unset here) to be
  # greater than minReadySeconds, so 600 or more is rejected at apply time.
  expect_template_failure "${chart}" "worker: minReadySeconds at the 600s progress deadline is rejected" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set minReadySeconds=600
  local min_ready_max
  min_ready_max="$(render "${chart}" min-ready-max --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set minReadySeconds=599)"
  assert_eq "worker: minReadySeconds just under the progress deadline is accepted" \
    "599" "$(q "${min_ready_max}" "${dep} | .spec.minReadySeconds")"

  local probed
  probed="$(render "${chart}" probes --values "${CHARTS_DIR}/${chart}/ci/health-check-values.yaml")"
  assert_eq "worker: readiness probe checks the HTTP health endpoint on a numeric port" \
    "/health 8081 0 5 5 3 1" \
    "$(q "${probed}" "${ctr} | .readinessProbe | [.httpGet.path, .httpGet.port, .initialDelaySeconds, .periodSeconds, .timeoutSeconds, .failureThreshold, .successThreshold] | join(\" \")")"
  assert_eq "worker: startup probe defaults to the readiness path and port" \
    "/health 8081 5 30" \
    "$(q "${probed}" "${ctr} | .startupProbe | [.httpGet.path, .httpGet.port, .periodSeconds, .failureThreshold] | join(\" \")")"
  assert_eq "worker: a health check still exposes no container port or Service" \
    " 0" "$(q "${probed}" "${ctr} | .ports") $(count "${probed}" Service)"
  assert_eq "worker: no liveness probe is rendered" \
    "" "$(q "${probed}" "${ctr} | .livenessProbe")"
  local readiness_only
  readiness_only="$(render "${chart}" readiness-only --values "${CHARTS_DIR}/${chart}/ci/health-check-values.yaml" --set probes.startup.enabled=false)"
  assert_eq "worker: startup probe is optional" \
    "" "$(q "${readiness_only}" "${ctr} | .startupProbe")"
  expect_template_failure "${chart}" "worker: a readiness probe without a port is rejected" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set probes.readiness.enabled=true
  expect_template_failure "${chart}" "worker: a startup probe without a port is rejected" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set probes.startup.enabled=true
  local spot_probed
  spot_probed="$(render "${chart}" spot-probes --values "${CHARTS_DIR}/${chart}/ci/spot-burst-values.yaml" --values "${CHARTS_DIR}/${chart}/ci/health-check-values.yaml")"
  assert_eq "worker: baseline and Spot Deployments both get minReadySeconds and the readiness probe" \
    "2 10 10 /health /health" \
    "$(q "${spot_probed}" "[.[] | select(.kind == \"Deployment\")] | [length, .[0].spec.minReadySeconds, .[1].spec.minReadySeconds, .[0].spec.template.spec.containers[0].readinessProbe.httpGet.path, .[1].spec.template.spec.containers[0].readinessProbe.httpGet.path] | join(\" \")")"

  # --- HPA toggling ---------------------------------------------------------
  assert_eq "worker: no HPA by default" \
    "0" "$(count "${default}" HorizontalPodAutoscaler)"
  assert_eq "worker: HPA rendered when autoscaling.enabled" \
    "1" "$(count "${full}" HorizontalPodAutoscaler)"
  assert_eq "worker: Deployment omits replicas when the HPA owns scale" \
    "" "$(q "${full}" "${dep} | .spec.replicas")"

  # --- zone spread (on by default) ------------------------------------------
  local tsc="${dep} | .spec.template.spec.topologySpreadConstraints"
  assert_eq "worker: default zone spread constraint is rendered" \
    "1 topology.kubernetes.io/zone ScheduleAnyway" \
    "$(q "${default}" "${tsc}[0] | [.maxSkew, .topologyKey, .whenUnsatisfiable] | join(\" \")")"
  assert_eq "worker: default zone spread selects this chart's pods" \
    "rvn-eks-worker test-release" \
    "$(q "${default}" "${tsc}[0].labelSelector.matchLabels | [.\"app.kubernetes.io/name\", .\"app.kubernetes.io/instance\"] | join(\" \")")"
  assert_eq "worker: explicit topologySpreadConstraints replace the default" \
    "1 kubernetes.io/hostname" \
    "$(q "${full}" "${tsc} | [length, .[0].topologyKey] | join(\" \")")"
  local zone_off
  zone_off="$(render "${chart}" zone-off --values "${CHARTS_DIR}/${chart}/ci/zone-routing-off-values.yaml")"
  assert_eq "worker: no spread constraint when topologySpread is disabled" \
    "" "$(q "${zone_off}" "${tsc}")"

  # A worker loses in-flight work when it is evicted, so a fleet drained all at
  # once loses all of it. The budget is on by default wherever it can be, and
  # skipped where it would block drains instead of pacing them.
  local pdb='.[] | select(.kind == "PodDisruptionBudget")'
  assert_eq "worker: no PodDisruptionBudget on the single-replica default" \
    "0" "$(count "${default}" PodDisruptionBudget)"
  assert_eq "worker: PodDisruptionBudget rendered above the replica floor" \
    "1" "$(count "${full}" PodDisruptionBudget)"
  assert_eq "worker: PodDisruptionBudget keeps minAvailable and lets unhealthy pods go" \
    "1 AlwaysAllow" "$(q "${full}" "${pdb} | [.spec.minAvailable, .spec.unhealthyPodEvictionPolicy] | join(\" \")")"
  assert_eq "worker: PodDisruptionBudget selects this release's pods" \
    "rvn-eks-worker test-release" \
    "$(q "${full}" "${pdb} | .spec.selector.matchLabels | [.\"app.kubernetes.io/name\", .\"app.kubernetes.io/instance\"] | join(\" \")")"
  local pdb_single
  pdb_single="$(render "${chart}" pdb-single --values "${CHARTS_DIR}/${chart}/ci/pdb-single-replica-values.yaml")"
  assert_eq "worker: PodDisruptionBudget skipped when it would block every drain" \
    "0" "$(count "${pdb_single}" PodDisruptionBudget)"

  test_secrets_contract "${chart}" "${full}" "${default}" Deployment
  test_spot_burst_chart rvn-eks-worker
}

################################################################################
# rvn-eks-cron
################################################################################

test_rvn_eks_cron() {
  local chart=rvn-eks-cron
  local default full
  default="$(render "${chart}" default --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml")"
  full="$(render "${chart}" full --values "${CHARTS_DIR}/${chart}/ci/full-values.yaml")"

  local cj='.[] | select(.kind == "CronJob")'
  local ctr="${cj} | .spec.jobTemplate.spec.template.spec.containers[0]"

  assert_eq "cron: a CronJob is rendered" "1" "$(count "${default}" CronJob)"
  assert_eq "cron: schedule comes from values" \
    "0 3 * * *" "$(q "${default}" "${cj} | .spec.schedule")"
  assert_eq "cron: image maps repository:tag" \
    "123456789012.dkr.ecr.us-east-1.amazonaws.com/demo-cron:v1.2.3" \
    "$(q "${default}" "${ctr} | .image")"
  assert_eq "cron: args are passed through" \
    "rake db:cleanup" "$(q "${default}" "${ctr} | .args | join(\" \")")"
  assert_eq "cron: env is mapped" \
    "LOG_LEVEL" "$(q "${default}" "[${ctr} | .env[].name] | join(\" \")")"
  assert_eq "cron: resources are rendered" \
    "256Mi" "$(q "${default}" "${ctr} | .resources.requests.memory")"
  assert_eq "cron: ServiceAccount name defaults to the fullname" \
    "test-release-rvn-eks-cron" \
    "$(q "${default}" '.[] | select(.kind == "ServiceAccount") | .metadata.name')"

  # --- cron defaults --------------------------------------------------------
  assert_eq "cron: concurrencyPolicy defaults to Allow" \
    "Allow" "$(q "${default}" "${cj} | .spec.concurrencyPolicy")"
  assert_eq "cron: history limits default to 3/1" \
    "3 1" \
    "$(q "${default}" "${cj} | [.spec.successfulJobsHistoryLimit, .spec.failedJobsHistoryLimit] | join(\" \")")"
  assert_eq "cron: no timeZone unless set" \
    "" "$(q "${default}" "${cj} | .spec.timeZone")"
  assert_eq "cron: no startingDeadlineSeconds unless set" \
    "" "$(q "${default}" "${cj} | .spec.startingDeadlineSeconds")"
  assert_eq "cron: restartPolicy defaults to OnFailure" \
    "OnFailure" "$(q "${default}" "${cj} | .spec.jobTemplate.spec.template.spec.restartPolicy")"

  # --- cron knobs -----------------------------------------------------------
  assert_eq "cron: schedule, timeZone and concurrencyPolicy come from values" \
    "*/15 * * * * America/New_York Forbid" \
    "$(q "${full}" "${cj} | [.spec.schedule, .spec.timeZone, .spec.concurrencyPolicy] | join(\" \")")"
  assert_eq "cron: history limits come from values" \
    "1 5" \
    "$(q "${full}" "${cj} | [.spec.successfulJobsHistoryLimit, .spec.failedJobsHistoryLimit] | join(\" \")")"
  assert_eq "cron: startingDeadlineSeconds comes from values" \
    "120" "$(q "${full}" "${cj} | .spec.startingDeadlineSeconds")"
  assert_eq "cron: job knobs come from values" \
    "0 600 3600 Never" \
    "$(q "${full}" "${cj} | .spec.jobTemplate.spec | [.backoffLimit, .activeDeadlineSeconds, .ttlSecondsAfterFinished, .template.spec.restartPolicy] | join(\" \")")"

  # --- no long-running or load-balancer surface -----------------------------
  assert_eq "cron: renders no Service" "0" "$(count "${full}" Service)"
  assert_eq "cron: renders no Deployment" "0" "$(count "${full}" Deployment)"
  assert_eq "cron: renders no TargetGroupBinding" \
    "0" "$(count "${full}" TargetGroupBinding)"

  test_secrets_contract "${chart}" "${full}" "${default}" CronJob
}

################################################################################
# The ravion.secrets contract (ENG-5034), asserted identically for all charts.
################################################################################

test_secrets_contract() {
  local chart="$1" with_secrets="$2" without_secrets="$3" workload_kind="$4"
  local es='.[] | select(.kind == "ExternalSecret")'
  local ctr
  if [[ "${workload_kind}" == "CronJob" ]]; then
    ctr='.[] | select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec.containers[0]'
  else
    ctr='.[] | select(.kind == "Deployment") | .spec.template.spec.containers[0]'
  fi

  # --- absent when no secrets ----------------------------------------------
  assert_eq "${chart}: no ExternalSecret when ravion.secrets is empty" \
    "0" "$(count "${without_secrets}" ExternalSecret)"
  assert_eq "${chart}: no Secret object when ravion.secrets is empty" \
    "0" "$(count "${without_secrets}" Secret)"

  # --- one ExternalSecret targeting a chart-managed Secret ------------------
  assert_eq "${chart}: one ExternalSecret when secrets are supplied" \
    "1" "$(count "${with_secrets}" ExternalSecret)"
  assert_eq "${chart}: uses the external-secrets.io/v1 API (the only served version)" \
    "external-secrets.io/v1" "$(q "${with_secrets}" "${es} | .apiVersion")"
  assert_eq "${chart}: targets a chart-managed Secret it owns" \
    "test-release-${chart}-secrets Owner" \
    "$(q "${with_secrets}" "${es} | [.spec.target.name, .spec.target.creationPolicy] | join(\" \")")"
  assert_eq "${chart}: refresh interval comes from values" \
    "1h" "$(q "${with_secrets}" "${es} | .spec.refreshInterval")"

  # --- remoteRef mapping, including property and version --------------------
  local db='.spec.data[] | select(.secretKey == "DB_PASSWORD")'
  assert_eq "${chart}: remoteRef.key is the supplied ARN" \
    "arn:aws:secretsmanager:us-east-1:123456789012:secret:db-AbCdEf" \
    "$(q "${with_secrets}" "${es} | ${db} | .remoteRef.key")"
  assert_eq "${chart}: remoteRef.property carries the JSON key" \
    "password" "$(q "${with_secrets}" "${es} | ${db} | .remoteRef.property")"

  # --- provider routing to the right SecretStore ----------------------------
  assert_eq "${chart}: mixed providers default the store to ravion-aws" \
    "ravion-aws ClusterSecretStore" \
    "$(q "${with_secrets}" "${es} | [.spec.secretStoreRef.name, .spec.secretStoreRef.kind] | join(\" \")")"
  assert_eq "${chart}: secretsManager entries do not override the store" \
    "" "$(q "${with_secrets}" "${es} | ${db} | .sourceRef")"
  local flags='.spec.data[] | select(.secretKey == "FEATURE_FLAGS")'
  assert_eq "${chart}: parameterStore entries override to the SSM store" \
    "ravion-aws-parameter-store ClusterSecretStore" \
    "$(q "${with_secrets}" "${es} | ${flags} | [.sourceRef.storeRef.name, .sourceRef.storeRef.kind] | join(\" \")")"
  assert_eq "${chart}: a reference without property omits property" \
    "" "$(q "${with_secrets}" "${es} | ${flags} | .remoteRef.property")"

  # --- env wiring -----------------------------------------------------------
  assert_eq "${chart}: every secret reference lands as a container env var" \
    "true" \
    "$(q "${with_secrets}" "([${ctr} | .env[] | select(.valueFrom.secretKeyRef != null) | .name] | join(\",\")) == ([${es} | .spec.data[].secretKey] | join(\",\"))")"
  assert_eq "${chart}: both providers reach the container env" \
    "DB_PASSWORD FEATURE_FLAGS" \
    "$(q "${with_secrets}" "[${ctr} | .env[] | select(.valueFrom.secretKeyRef != null) | .name | select(. == \"DB_PASSWORD\" or . == \"FEATURE_FLAGS\")] | join(\" \")")"
  assert_eq "${chart}: env var reads from the chart-managed Secret" \
    "test-release-${chart}-secrets DB_PASSWORD" \
    "$(q "${with_secrets}" "${ctr} | .env[] | select(.name == \"DB_PASSWORD\") | [.valueFrom.secretKeyRef.name, .valueFrom.secretKeyRef.key] | join(\" \")")"

  # --- the load-bearing invariant: no secret VALUE anywhere -----------------
  assert_eq "${chart}: no env entry for a secret carries an inline value" \
    "0" \
    "$(q "${with_secrets}" "[${ctr} | .env[] | select(.name == \"DB_PASSWORD\") | select(has(\"value\"))] | length")"
  assert_eq "${chart}: chart renders no Secret object of its own" \
    "0" "$(count "${with_secrets}" Secret)"
}

################################################################################
# rvn-aks-web, rvn-aks-worker, rvn-aks-cron
#
# Ported from the rvn-eks-* charts. These cover what differs on AKS: the
# LoadBalancer Service that replaces the TargetGroupBinding, the single Key
# Vault store, Workload Identity service accounts and pod labels, and AKS Spot
# placement.
################################################################################

# Key Vault references: one store, keys passed through unchanged.
test_aks_secrets() {
  local chart="$1" full="$2"
  local es='.[] | select(.kind == "ExternalSecret")'
  assert_eq "${chart}: secrets use the single ravion-azure ClusterSecretStore" \
    "ravion-azure ClusterSecretStore" \
    "$(q "${full}" "${es} | [.spec.secretStoreRef.name, .spec.secretStoreRef.kind] | join(\" \")")"
  assert_eq "${chart}: no entry overrides the store" \
    "0" "$(q "${full}" "[${es} | .spec.data[] | select(has(\"sourceRef\"))] | length")"
  assert_eq "${chart}: secret names and object-type prefixes reach ESO unchanged" \
    "db-secret secret/feature-flags" \
    "$(q "${full}" "[${es} | .spec.data[] | .remoteRef.key] | (.[0] + \" \" + .[-1])")"
  assert_eq "${chart}: property extracts a JSON key" \
    "password" "$(q "${full}" "${es} | .spec.data[0].remoteRef.property")"
  expect_template_failure "${chart}" "${chart}: rejects an AWS ARN as a secret key" \
    --values "$(chart_path "${chart}")/ci/default-values.yaml" \
    --set-json 'ravion.secrets=[{"name":"X","key":"arn:aws:secretsmanager:us-east-1:123456789012:secret:x"}]'
  expect_template_failure "${chart}" "${chart}: rejects a Secret Manager resource name as a secret key" \
    --values "$(chart_path "${chart}")/ci/default-values.yaml" \
    --set-json 'ravion.secrets=[{"name":"X","key":"projects/p/secrets/x"}]'
  expect_template_failure "${chart}" "${chart}: rejects the AWS provider field" \
    --values "$(chart_path "${chart}")/ci/default-values.yaml" \
    --set-json 'ravion.secrets=[{"name":"X","key":"x","provider":"secretsManager"}]'
}

# Workload Identity: stable name, client-id annotation, and the opt-in pod label.
test_aks_service_account() {
  local chart="$1" default="$2" full="$3"
  local sa='.[] | select(.kind == "ServiceAccount")'
  local pods='.[] | select(.kind == "Deployment" or .kind == "CronJob") | (.spec.template.metadata.labels // .spec.jobTemplate.spec.template.metadata.labels)'
  assert_eq "${chart}: ServiceAccount is named after the release" \
    "test-release-${chart}" "$(q "${default}" "${sa} | .metadata.name")"
  assert_eq "${chart}: without a managed identity the ServiceAccount carries no annotation" \
    "" "$(q "${default}" "${sa} | .metadata.annotations")"
  assert_eq "${chart}: without a managed identity pods do not opt into the webhook" \
    "" "$(q "${default}" "${pods} | .\"azure.workload.identity/use\"")"
  assert_eq "${chart}: azureClientId becomes the Workload Identity annotation beside other annotations" \
    "00000000-0000-0000-0000-00000000c11e shop" \
    "$(q "${full}" "${sa} | [.metadata.annotations.\"azure.workload.identity/client-id\", .metadata.annotations.\"example.com/owner\"] | join(\" \")")"
  assert_eq "${chart}: pods carry the azure.workload.identity/use label" \
    "true" "$(q "${full}" "${pods} | .\"azure.workload.identity/use\"")"
  assert_eq "${chart}: no GKE or EKS identity annotation remains" \
    "0" "$(q "${full}" "[.. | select(. == \"iam.gke.io/gcp-service-account\" or . == \"eks.amazonaws.com/role-arn\")] | length")"
  expect_template_failure "${chart}" "${chart}: azureClientId must be a GUID" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set serviceAccount.azureClientId=demo@demo-project.iam.gserviceaccount.com
}

# Spot burst: baseline off AKS Spot nodes, Spot pool on them and tolerating the
# taint AKS puts on every Spot node pool.
test_aks_spot_burst() {
  local chart="$1"
  local burst
  burst="$(render "${chart}" aks-spot-burst --values "${CHARTS_DIR}/${chart}/ci/spot-burst-values.yaml")"
  local baseline='.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$") | not))'
  local spot='.[] | select(.kind == "Deployment" and (.metadata.name | test("-spot$")))'
  local terms='.spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms'
  local key='kubernetes.azure.com/scalesetpriority'
  assert_eq "${chart}: two Deployments and one ScaledObject in burst mode" \
    "2 1 0" "$(count "${burst}" Deployment) $(count "${burst}" ScaledObject) $(count "${burst}" HorizontalPodAutoscaler)"
  assert_eq "${chart}: every baseline term excludes AKS Spot nodes" \
    "NotIn spot" "$(q "${burst}" "[${baseline} | ${terms}[].matchExpressions[] | select(.key == \"${key}\") | .operator + \" \" + .values[0]] | unique | join(\",\")")"
  assert_eq "${chart}: every Spot term requires AKS Spot nodes" \
    "In spot" "$(q "${burst}" "[${spot} | ${terms}[].matchExpressions[] | select(.key == \"${key}\") | .operator + \" \" + .values[0]] | unique | join(\",\")")"
  assert_eq "${chart}: user terms are kept, one Spot requirement each" \
    "2 2" "$(q "${burst}" "${baseline} | ${terms} | length") $(q "${burst}" "${spot} | ${terms} | length")"
  assert_eq "${chart}: no AWS or GKE capacity labels remain" \
    "0" "$(q "${burst}" "[.. | select(. == \"eks.amazonaws.com/capacityType\" or . == \"karpenter.sh/capacity-type\" or . == \"eks.amazonaws.com/compute-type\" or . == \"cloud.google.com/gke-spot\")] | length")"
  assert_eq "${chart}: only the Spot pool tolerates the AKS Spot taint" \
    " ${key}=spot:NoSchedule" \
    "$(q "${burst}" "[${baseline} | .spec.template.spec.tolerations[]? | .key + \"=\" + .value + \":\" + .effect] | join(\",\")") $(q "${burst}" "[${spot} | .spec.template.spec.tolerations[]? | .key + \"=\" + .value + \":\" + .effect] | join(\",\")")"
  assert_eq "${chart}: user tolerations stay ahead of the Spot toleration" \
    "dedicated ${key}" \
    "$(q "$(render "${chart}" aks-spot-tol --values "${CHARTS_DIR}/${chart}/ci/spot-burst-values.yaml" \
      --set-json 'tolerations=[{"key":"dedicated","operator":"Exists","effect":"NoSchedule"}]')" \
      "[${spot} | .spec.template.spec.tolerations[].key] | join(\" \")")"
  if helm template test-release "$(chart_path "${chart}")" --values "${CHARTS_DIR}/${chart}/ci/spot-burst-values.yaml" \
    --set spotBurst.kedaEnabled=false >"${WORK_DIR}/aks-missing-keda.out" 2>&1; then
    fail "${chart}: burst requires the AKS add-ons KEDA" "clear prerequisite error" "render succeeded"
  elif grep -q "rvn-aks-addons" "${WORK_DIR}/aks-missing-keda.out"; then
    pass "${chart}: burst requires the AKS add-ons KEDA"
  else
    fail "${chart}: burst requires the AKS add-ons KEDA" "rvn-aks-addons in error" "$(cat "${WORK_DIR}/aks-missing-keda.out")"
  fi
}

test_rvn_aks_web() {
  local chart=rvn-aks-web
  local default full internal
  default="$(render "${chart}" default --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml")"
  full="$(render "${chart}" full --values "${CHARTS_DIR}/${chart}/ci/full-values.yaml")"
  internal="$(render "${chart}" internal --values "${CHARTS_DIR}/${chart}/ci/internal-load-balancer-values.yaml")"
  local lb='.[] | select(.kind == "Service" and .spec.type == "LoadBalancer")'
  local svc='.[] | select(.kind == "Service" and .spec.type == "ClusterIP")'
  local dep='.[] | select(.kind == "Deployment")'
  local ann='service.beta.kubernetes.io'

  assert_eq "web: image maps an Azure Container Registry repository:tag" \
    "demoregistry.azurecr.io/demo-web:v1.2.3" \
    "$(q "${default}" "${dep} | .spec.template.spec.containers[0].image")"
  assert_eq "web: a ClusterIP Service is always rendered" \
    "test-release-rvn-aks-web" "$(q "${default}" "${svc} | .metadata.name")"
  assert_eq "web: probes speak HTTP by default" \
    "HTTP HTTP" "$(q "${default}" "${dep} | .spec.template.spec.containers[0] | [.livenessProbe.httpGet.scheme, .readinessProbe.httpGet.scheme] | join(\" \")")"
  local https
  https="$(render "${chart}" https --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set probes.scheme=HTTPS --set probes.startup.enabled=true)"
  assert_eq "web: an application serving TLS gets HTTPS probes" \
    "HTTPS HTTPS HTTPS" "$(q "${https}" "${dep} | .spec.template.spec.containers[0] | [.livenessProbe.httpGet.scheme, .readinessProbe.httpGet.scheme, .startupProbe.httpGet.scheme] | join(\" \")")"
  assert_eq "web: nothing load-balancer related renders by default" \
    "1 0 0 0" \
    "$(count "${default}" Service) $(count "${default}" Gateway) $(count "${default}" HTTPRoute) $(count "${default}" TargetGroupBinding)"
  assert_eq "web: no explicit readiness gate" \
    "" "$(q "${full}" "${dep} | .spec.template.spec.readinessGates")"

  assert_eq "web: public load balancer is a separate Service pinned to the reserved public IP" \
    "test-release-rvn-aks-web-lb LoadBalancer Local lb-demo-web demo-aks-rg" \
    "$(q "${full}" "${lb} | [.metadata.name, .spec.type, .spec.externalTrafficPolicy, .metadata.annotations.\"${ann}/azure-pip-name\", .metadata.annotations.\"${ann}/azure-load-balancer-resource-group\"] | join(\" \")")"
  assert_eq "web: the ClusterIP Service keeps its type beside the load balancer" \
    "ClusterIP" "$(q "${full}" '.[] | select(.kind == "Service" and .metadata.name == "test-release-rvn-aks-web") | .spec.type')"
  assert_eq "web: public load balancer is not internal and keeps user annotations" \
    " 10" \
    "$(q "${full}" "${lb} | .metadata.annotations.\"${ann}/azure-load-balancer-internal\"") $(q "${full}" "${lb} | .metadata.annotations.\"${ann}/azure-load-balancer-tcp-idle-timeout\"")"
  assert_eq "web: load balancer forwards port 80 to the container's http port, with source ranges and affinity" \
    "80 http 203.0.113.0/24,198.51.100.0/24 ClientIP" \
    "$(q "${full}" "${lb} | [(.spec.ports[0].port | tostring), .spec.ports[0].targetPort, (.spec.loadBalancerSourceRanges | join(\",\")), .spec.sessionAffinity] | join(\" \")")"
  assert_eq "web: load balancer selects the workload's pods" \
    "rvn-aks-web test-release" \
    "$(q "${full}" "${lb} | [.spec.selector.\"app.kubernetes.io/name\", .spec.selector.\"app.kubernetes.io/instance\"] | join(\" \")")"

  assert_eq "web: internal load balancer uses the subnet and static private IP" \
    "true aks-nodes 10.240.0.250" \
    "$(q "${internal}" "${lb} | [.metadata.annotations.\"${ann}/azure-load-balancer-internal\", .metadata.annotations.\"${ann}/azure-load-balancer-internal-subnet\", .metadata.annotations.\"${ann}/azure-load-balancer-ipv4\"] | join(\" \")")"
  assert_eq "web: internal load balancer carries no public IP annotation and no source ranges or affinity" \
    "  " \
    "$(q "${internal}" "${lb} | .metadata.annotations.\"${ann}/azure-pip-name\"") $(q "${internal}" "${lb} | .spec.loadBalancerSourceRanges") $(q "${internal}" "${lb} | .spec.sessionAffinity")"
  assert_eq "web: an ephemeral public load balancer renders no address annotations" \
    "" \
    "$(q "$(render "${chart}" ephemeral --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set loadBalancer.enabled=true)" "${lb} | .metadata.annotations")"
  assert_eq "web: spot burst load balancer selects both pools" \
    "test-release" \
    "$(q "$(render "${chart}" lb-burst --values "${CHARTS_DIR}/${chart}/ci/spot-burst-values.yaml" --set loadBalancer.enabled=true)" "${lb} | .spec.selector | to_entries | map(.value) | join(\" \")")"
  expect_template_failure "${chart}" "web: a public IP is rejected on an internal load balancer" \
    --values "${CHARTS_DIR}/${chart}/ci/internal-load-balancer-values.yaml" --set loadBalancer.publicIpName=lb-demo-web
  expect_template_failure "${chart}" "web: a private IP is rejected on a public load balancer" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set loadBalancer.enabled=true --set loadBalancer.privateIpAddress=10.0.0.5
  expect_template_failure "${chart}" "web: an invalid private IP is rejected" \
    --values "${CHARTS_DIR}/${chart}/ci/internal-load-balancer-values.yaml" --set loadBalancer.privateIpAddress=10.0.0
  expect_template_failure "${chart}" "web: an unknown session affinity is rejected" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set loadBalancer.enabled=true --set loadBalancer.sessionAffinity=GENERATED_COOKIE
  expect_template_failure "${chart}" "web: the GKE gateway value is rejected" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set gateway.enabled=true
  expect_template_failure "${chart}" "web: the removed targetGroupArns value is rejected" \
    --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" \
    --set-json 'targetGroupArns=["arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/x/y"]'

  test_aks_secrets "${chart}" "${full}"
  test_aks_service_account "${chart}" "${default}" "${full}"
  test_aks_spot_burst "${chart}"
}

test_rvn_aks_worker() {
  local chart=rvn-aks-worker
  local default full
  default="$(render "${chart}" default --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml")"
  full="$(render "${chart}" full --values "${CHARTS_DIR}/${chart}/ci/full-values.yaml")"
  assert_eq "worker: image maps an Azure Container Registry repository:tag" \
    "demoregistry.azurecr.io/demo-worker:v1.2.3" \
    "$(q "${default}" '.[] | select(.kind == "Deployment") | .spec.template.spec.containers[0].image')"
  assert_eq "worker: renders no Service or load balancer" \
    "0" "$(count "${full}" Service)"
  test_aks_secrets "${chart}" "${full}"
  test_aks_service_account "${chart}" "${default}" "${full}"
  test_aks_spot_burst "${chart}"
}

test_rvn_aks_cron() {
  local chart=rvn-aks-cron
  local default full
  default="$(render "${chart}" default --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml")"
  full="$(render "${chart}" full --values "${CHARTS_DIR}/${chart}/ci/full-values.yaml")"
  local cj='.[] | select(.kind == "CronJob")'
  assert_eq "cron: a CronJob runs the Azure Container Registry image on its schedule" \
    "0 3 * * * demoregistry.azurecr.io/demo-cron:v1.2.3" \
    "$(q "${default}" "${cj} | .spec.schedule + \" \" + .spec.jobTemplate.spec.template.spec.containers[0].image")"
  assert_eq "cron: the job pod runs as the Workload Identity service account" \
    "demo-cron" "$(q "${full}" "${cj} | .spec.jobTemplate.spec.template.spec.serviceAccountName")"
  assert_eq "cron: unset deadlines and retention are omitted" \
    "false false false" \
    "$(q "${default}" "${cj} | [(.spec | has(\"startingDeadlineSeconds\")), (.spec.jobTemplate.spec | has(\"activeDeadlineSeconds\")), (.spec.jobTemplate.spec | has(\"ttlSecondsAfterFinished\"))] | join(\" \")")"
  assert_eq "cron: zero starting deadline and zero retention are rendered, not dropped" \
    "0 0" \
    "$(q "$(render "${chart}" zero --values "${CHARTS_DIR}/${chart}/ci/default-values.yaml" --set startingDeadlineSeconds=0 --set job.ttlSecondsAfterFinished=0)" "${cj} | (.spec.startingDeadlineSeconds | tostring) + \" \" + (.spec.jobTemplate.spec.ttlSecondsAfterFinished | tostring)")"
  test_aks_secrets "${chart}" "${full}"
  test_aks_service_account "${chart}" "${default}" "${full}"
}

################################################################################
# karpenter-resources (compute/eks/addons)
################################################################################

test_karpenter_resources() {
  local chart="karpenter-resources"
  local default positive with_key ebs static
  default="$(render "${chart}" default --values "$(chart_path "${chart}")/ci/default-values.yaml")"
  positive="$(render "${chart}" positive --values "$(chart_path "${chart}")/ci/default-values.yaml" --set spotWarm.minInstances=3)"
  with_key="$(render "${chart}" customer-key --values "$(chart_path "${chart}")/ci/customer-key-values.yaml")"
  ebs='.[] | select(.kind == "EC2NodeClass") | .spec.blockDeviceMappings[0]'
  static='.[] | select(.kind == "NodePool") | select(.metadata.name == "spot-warm")'

  assert_eq "${chart}: renders one EC2NodeClass and one NodePool" \
    "1 1" "$(count "${default}" EC2NodeClass) $(count "${default}" NodePool)"
  assert_eq "${chart}: zero warm instances omits the static NodePool" \
    "1" "$(count "${default}" NodePool)"
  assert_eq "${chart}: positive warm instances render a second NodePool" \
    "2" "$(count "${positive}" NodePool)"
  assert_eq "${chart}: static pool uses the requested replicas and replacement headroom" \
    "3 4" "$(q "${positive}" "${static} | [.spec.replicas, .spec.limits.nodes] | join(\" \")")"
  assert_eq "${chart}: static pool is Spot-only and inherits scheduling constraints" \
    "linux amd64 spot c,m,r Gt 2" \
    "$(q "${positive}" "${static} | [.spec.template.spec.requirements[0].values[0], .spec.template.spec.requirements[1].values[0], .spec.template.spec.requirements[2].values[0], (.spec.template.spec.requirements[3].values | join(\",\")), (.spec.template.spec.requirements[4].operator + \" \" + .spec.template.spec.requirements[4].values[0])] | join(\" \")")"
  assert_eq "${chart}: static pool reuses the default class and expiration" \
    "default 720h" "$(q "${positive}" "${static} | [.spec.template.spec.nodeClassRef.name, .spec.template.spec.expireAfter] | join(\" \")")"
  assert_eq "${chart}: static pool has no dynamic-only controls" \
    "limits replicas template" "$(q "${positive}" "${static} | .spec | keys | sort | join(\" \")")"
  assert_eq "${chart}: static pool template has only permitted fields" \
    "expireAfter nodeClassRef requirements" "$(q "${positive}" "${static} | .spec.template.spec | keys | sort | join(\" \")")"

  if helm template test-release "$(chart_path "${chart}")" --set spotWarm.minInstances=-1 >/dev/null 2>&1; then
    fail "${chart}: negative warm instance count is rejected" "helm template failure" "helm template succeeded"
  else
    pass "${chart}: negative warm instance count is rejected"
  fi
  if helm template test-release "$(chart_path "${chart}")" --set spotWarm.minInstances=1.5 >/dev/null 2>&1; then
    fail "${chart}: fractional warm instance count is rejected" "helm template failure" "helm template succeeded"
  else
    pass "${chart}: fractional warm instance count is rejected"
  fi

  # The Terraform module hands the chart kmsKeyId "" when no customer key is
  # set; the manifest must then carry no kmsKeyID at all, or Karpenter would
  # try to use an empty key and fail every launch.
  assert_eq "${chart}: no customer key omits kmsKeyID from the manifest" \
    "false" "$(q "${default}" "${ebs} | .ebs | has(\"kmsKeyID\")")"
  assert_eq "${chart}: root volume is always encrypted" \
    "true" "$(q "${default}" "${ebs} | .ebs.encrypted")"
  assert_eq "${chart}: root volume is marked as the root device and deleted with the node" \
    "true true" "$(q "${default}" "${ebs} | .rootVolume") $(q "${default}" "${ebs} | .ebs.deleteOnTermination")"
  assert_eq "${chart}: default root volume is 20Gi gp3 on /dev/xvda" \
    "/dev/xvda 20Gi gp3" "$(q "${default}" "${ebs} | .deviceName") $(q "${default}" "${ebs} | .ebs.volumeSize") $(q "${default}" "${ebs} | .ebs.volumeType")"
  assert_eq "${chart}: IMDSv2 is required with a hop limit of 1" \
    "required 1" "$(q "${default}" '.[] | select(.kind == "EC2NodeClass") | .spec.metadataOptions.httpTokens') $(q "${default}" '.[] | select(.kind == "EC2NodeClass") | .spec.metadataOptions.httpPutResponseHopLimit')"

  assert_eq "${chart}: a customer-managed key is rendered as kmsKeyID" \
    "arn:aws:kms:us-east-2:123456789012:key/11111111-2222-3333-4444-555555555555" \
    "$(q "${with_key}" "${ebs} | .ebs.kmsKeyID")"
  assert_eq "${chart}: a customer root volume size reaches the manifest" \
    "50Gi" "$(q "${with_key}" "${ebs} | .ebs.volumeSize")"

  # Without a floor Karpenter packs a store onto the cheapest node its request
  # fits, and the store then exhausts it. The spot-warm pool keeps its own sizing.
  local default_pool floorless
  default_pool='.[] | select(.kind == "NodePool") | select(.metadata.name == "default")'
  floorless="$(render "${chart}" floorless --values "$(chart_path "${chart}")/ci/default-values.yaml" --set nodePool.minInstanceMemoryMiB=0)"
  assert_eq "${chart}: default pool launches nothing below 8 GiB" \
    "Gt 8191" "$(q "${default}" "${default_pool} | .spec.template.spec.requirements[] | select(.key == \"karpenter.k8s.aws/instance-memory\") | .operator + \" \" + .values[0]")"
  assert_eq "${chart}: a zero floor omits the memory requirement" \
    "0" "$(q "${floorless}" "[${default_pool} | .spec.template.spec.requirements[] | select(.key == \"karpenter.k8s.aws/instance-memory\")] | length")"
  assert_eq "${chart}: the static pool has no memory floor" \
    "0" "$(q "${positive}" "[${static} | .spec.template.spec.requirements[] | select(.key == \"karpenter.k8s.aws/instance-memory\")] | length")"

  # The add-on stores get On-Demand nodes of their own, large enough for a
  # Prometheus replica, tainted so nothing else lands there, and only
  # consolidated once empty.
  local stateful stateful_pool
  stateful="$(render "${chart}" stateful --values "$(chart_path "${chart}")/ci/default-values.yaml" --set statefulPool.enabled=true)"
  stateful_pool='.[] | select(.kind == "NodePool") | select(.metadata.name == "addon-stateful")'
  assert_eq "${chart}: no stateful pool unless enabled" \
    "0" "$(q "${default}" "[.[] | select(.kind == \"NodePool\") | select(.metadata.name == \"addon-stateful\")] | length")"
  assert_eq "${chart}: the stateful pool is On-Demand with at least 16 GiB" \
    "on-demand Gt 16383" "$(q "${stateful}" "${stateful_pool} | .spec.template.spec.requirements[] | select(.key == \"karpenter.sh/capacity-type\") | .values[0]") $(q "${stateful}" "${stateful_pool} | .spec.template.spec.requirements[] | select(.key == \"karpenter.k8s.aws/instance-memory\") | .operator + \" \" + .values[0]")"
  assert_eq "${chart}: the stateful pool is tainted for the stores alone" \
    "ravion.com/addon-stateful NoSchedule" "$(q "${stateful}" "${stateful_pool} | .spec.template.spec.taints[0] | .key + \" \" + .effect")"
  assert_eq "${chart}: the stateful pool only consolidates empty nodes" \
    "WhenEmpty" "$(q "${stateful}" "${stateful_pool} | .spec.disruption.consolidationPolicy")"

  # The stores carry do-not-disrupt, so a store node that starts deleting
  # without a bounded drain never finishes and holds the disruption budget. The
  # pool keeps its own expiry rather than the default pool's.
  local stateful_custom stateful_unbounded
  stateful_custom="$(render "${chart}" stateful-custom --values "$(chart_path "${chart}")/ci/default-values.yaml" \
    --set statefulPool.enabled=true --set statefulPool.expireAfter=336h --set statefulPool.terminationGracePeriod=30m)"
  stateful_unbounded="$(render "${chart}" stateful-unbounded --values "$(chart_path "${chart}")/ci/default-values.yaml" \
    --set statefulPool.enabled=true --set-json statefulPool.terminationGracePeriod=null)"
  assert_eq "${chart}: store nodes never expire and drain within an hour by default" \
    "Never 1h" "$(q "${stateful}" "${stateful_pool} | .spec.template.spec | [.expireAfter, .terminationGracePeriod] | join(\" \")")"
  assert_eq "${chart}: the default pool keeps its own expiry and no drain bound" \
    "720h false" "$(q "${stateful}" "${default_pool} | .spec.template.spec.expireAfter") $(q "${stateful}" "${default_pool} | .spec.template.spec | has(\"terminationGracePeriod\")")"
  assert_eq "${chart}: store node expiry and drain bound are configurable" \
    "336h 30m" "$(q "${stateful_custom}" "${stateful_pool} | .spec.template.spec | [.expireAfter, .terminationGracePeriod] | join(\" \")")"
  assert_eq "${chart}: a null drain bound omits terminationGracePeriod" \
    "false" "$(q "${stateful_unbounded}" "${stateful_pool} | .spec.template.spec | has(\"terminationGracePeriod\")")"
  if helm template test-release "$(chart_path "${chart}")" --values "$(chart_path "${chart}")/ci/default-values.yaml" \
    --set statefulPool.enabled=true --set statefulPool.terminationGracePeriod=Never >/dev/null 2>&1; then
    fail "${chart}: a drain bound that is not a duration is rejected" "helm template failure" "helm template succeeded"
  else
    pass "${chart}: a drain bound that is not a duration is rejected"
  fi
}

################################################################################
# thanos (compute/eks/addons)
################################################################################

test_thanos() {
  local chart="thanos"
  local default resilient
  default="$(render "${chart}" default --values "$(chart_path "${chart}")/ci/default-values.yaml")"
  resilient="$(render "${chart}" resilient --values "$(chart_path "${chart}")/ci/resilient-values.yaml")"

  assert_eq "${chart}: defaults run one query and one store with no budgets" \
    "1 1 0" "$(q "${default}" '.[] | select(.kind == "Deployment" and .metadata.name == "test-release-query") | .spec.replicas') $(q "${default}" '.[] | select(.kind == "Deployment" and .metadata.name == "test-release-store") | .spec.replicas') $(count "${default}" PodDisruptionBudget)"
  assert_eq "${chart}: defaults set no priority class" \
    "0" "$(q "${default}" '[.[] | select(.spec.template.spec.priorityClassName)] | length')"
  assert_eq "${chart}: two query and two store replicas" \
    "2 2" "$(q "${resilient}" '.[] | select(.kind == "Deployment" and .metadata.name == "test-release-query") | .spec.replicas') $(q "${resilient}" '.[] | select(.kind == "Deployment" and .metadata.name == "test-release-store") | .spec.replicas')"
  assert_eq "${chart}: each replicated component keeps one replica through a drain" \
    "1 1" "$(q "${resilient}" '[.[] | select(.kind == "PodDisruptionBudget") | .spec.minAvailable] | join(" ")')"
  assert_eq "${chart}: a budget selects only its own component" \
    "query store" "$(q "${resilient}" '[.[] | select(.kind == "PodDisruptionBudget") | .spec.selector.matchLabels."app.kubernetes.io/component"] | sort | join(" ")')"
  assert_eq "${chart}: replicas prefer distinct nodes" \
    "kubernetes.io/hostname ScheduleAnyway" "$(q "${resilient}" '.[] | select(.kind == "Deployment" and .metadata.name == "test-release-query") | .spec.template.spec.topologySpreadConstraints[0] | .topologyKey + " " + .whenUnsatisfiable')"
  assert_eq "${chart}: every component outranks applications" \
    "system-cluster-critical system-cluster-critical system-cluster-critical" "$(q "${resilient}" '[.[] | select(.kind == "Deployment" or .kind == "StatefulSet") | .spec.template.spec.priorityClassName] | join(" ")')"
  assert_eq "${chart}: the singleton compactor is never moved by Karpenter" \
    "1 true" "$(q "${resilient}" '.[] | select(.kind == "StatefulSet") | .spec.replicas') $(q "${resilient}" '.[] | select(.kind == "StatefulSet") | .spec.template.metadata.annotations."karpenter.sh/do-not-disrupt"')"

  # With two Prometheus replicas Query must reach every sidecar and merge
  # their copies of each series.
  local query_args='.[] | select(.kind == "Deployment" and .metadata.name == "test-release-query") | .spec.template.spec.containers[0].args'
  assert_eq "${chart}: Query reaches every sidecar and store through headless Services" \
    "None None" "$(q "${resilient}" '.[] | select(.kind == "Service" and .metadata.name == "test-release-sidecar-headless") | .spec.clusterIP') $(q "${resilient}" '.[] | select(.kind == "Service" and .metadata.name == "test-release-store-headless") | .spec.clusterIP')"
  assert_eq "${chart}: Query discovers the headless endpoints" \
    "2" "$(q "${resilient}" "[${query_args}[] | select(test(\"^--endpoint=dns\\\\+test-release-(sidecar|store)-headless\\\\.\"))] | length")"
  assert_eq "${chart}: Query merges Prometheus replicas by their label" \
    "1 0" "$(q "${resilient}" "[${query_args}[] | select(. == \"--query.replica-label=prometheus_replica\")] | length") $(q "${default}" "[${query_args}[] | select(test(\"replica-label\"))] | length")"
  assert_eq "${chart}: the compactor can be placed apart from Query and Store" \
    "addon-stateful none" "$(q "${resilient}" '.[] | select(.kind == "StatefulSet") | .spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[0].matchExpressions[0].values[0]') $(q "${resilient}" '.[] | select(.kind == "Deployment" and .metadata.name == "test-release-query") | .spec.template.spec.affinity.nodeAffinity // "none"')"
}

################################################################################
# statefulset-volume-migration (compute/eks/addons)
################################################################################

test_statefulset_volume_migration() {
  local chart="statefulset-volume-migration"
  local default job ctr role
  default="$(render "${chart}" default --values "$(chart_path "${chart}")/ci/default-values.yaml")"
  job='.[] | select(.kind == "Job")'
  ctr="${job} | .spec.template.spec.containers[0]"
  role='.[] | select(.kind == "Role")'

  assert_eq "${chart}: the Job runs the migration script with a busybox shell" \
    "registry.k8s.io/kubectl:v1.36.4 /tools/sh /scripts/migrate.sh public.ecr.aws/docker/library/busybox:1.37.0-musl" \
    "$(q "${default}" "${ctr} | .image") $(q "${default}" "${ctr} | .command | join(\" \")") $(q "${default}" "${job} | .spec.template.spec.initContainers[0].image")"
  assert_eq "${chart}: the Job runs the chart's own script" \
    "$(cat "$(chart_path "${chart}")/files/migrate.sh")" \
    "$(q "${default}" '.[] | select(.kind == "ConfigMap") | .data["migrate.sh"]')"
  assert_eq "${chart}: the Job targets the StatefulSet, its layout and the store's flush endpoint" \
    "ravion-loki ravion-operator true http://ravion-loki.ravion-operator.svc.cluster.local:3100/flush" \
    "$(q "${default}" "${ctr} | .env | map(select(.name == \"STATEFULSET\" or .name == \"NAMESPACE\" or .name == \"PERSISTENT\" or .name == \"FLUSH_URL\")) | map(.value) | join(\" \")")"
  assert_eq "${chart}: the Job runs after every install and upgrade of the release" \
    "post-install,post-upgrade" "$(q "${default}" "${job} | .metadata.annotations.\"helm.sh/hook\"")"
  assert_eq "${chart}: the Job may read and delete that one StatefulSet" \
    "statefulsets ravion-loki delete,get" \
    "$(q "${default}" "${role} | .rules[0] | .resources[0] + \" \" + .resourceNames[0] + \" \" + (.verbs | sort | join(\",\"))")"
  assert_eq "${chart}: and only that StatefulSet's pods, by ordinal" \
    "pods ravion-loki-0,ravion-loki-1,ravion-loki-2 delete,get" \
    "$(q "${default}" "${role} | .rules[1] | .resources[0] + \" \" + (.resourceNames | join(\",\")) + \" \" + (.verbs | sort | join(\",\"))")"
  assert_eq "${chart}: the Job can neither list nor watch" \
    "0" "$(q "${default}" "[${role} | .rules[].verbs[] | select(. == \"list\" or . == \"watch\")] | length")"
  if helm template test-release "$(chart_path "${chart}")" >/dev/null 2>&1; then
    fail "${chart}: a missing target is rejected" "helm template failure" "helm template succeeded"
  else
    pass "${chart}: a missing target is rejected"
  fi
}

################################################################################
# warm-capacity (compute/eks/addons)
################################################################################

test_warm_capacity() {
  local chart="warm-capacity"
  local default default_enabled full dep pod ctr
  default="$(render "${chart}" default --values "$(chart_path "${chart}")/ci/default-values.yaml")"
  default_enabled="$(render "${chart}" default-enabled --set enabled=true)"
  full="$(render "${chart}" full --values "$(chart_path "${chart}")/ci/full-values.yaml")"
  dep='.[] | select(.kind == "Deployment")'
  pod="${dep} | .spec.template.spec"
  ctr="${pod} | .containers[0]"

  assert_eq "${chart}: disabled values render no reservation objects" \
    "0 0" "$(count "${default}" Deployment) $(count "${default}" PriorityClass)"
  assert_eq "${chart}: enabled values render reservation and low priority class" \
    "1 1 -10 Never" \
    "$(count "${full}" Deployment) $(count "${full}" PriorityClass) $(q "${full}" '.[] | select(.kind == "PriorityClass") | .value') $(q "${full}" '.[] | select(.kind == "PriorityClass") | .preemptionPolicy')"
  assert_eq "${chart}: defaults reserve six executor slots plus a two-pod app surge" \
    "8 100m 256Mi 1Gi" \
    "$(q "${default_enabled}" "${dep} | .spec.replicas") $(q "${default_enabled}" "${ctr} | .resources.requests.cpu") $(q "${default_enabled}" "${ctr} | .resources.requests.memory") $(q "${default_enabled}" "${ctr} | .resources.requests.\"ephemeral-storage\"")"
  assert_eq "${chart}: reservation replicas and requests reach the pod" \
    "9 250m 512Mi 2Gi" \
    "$(q "${full}" "${dep} | .spec.replicas") $(q "${full}" "${ctr} | .resources.requests.cpu") $(q "${full}" "${ctr} | .resources.requests.memory") $(q "${full}" "${ctr} | .resources.requests.\"ephemeral-storage\"")"
  assert_eq "${chart}: placeholders terminate immediately and carry no API token" \
    "0 false" \
    "$(q "${full}" "${pod} | .terminationGracePeriodSeconds") $(q "${full}" "${pod} | .automountServiceAccountToken")"
  assert_eq "${chart}: node selection and tolerations are configurable" \
    "default dedicated apps NoSchedule" \
    "$(q "${full}" "${pod} | .nodeSelector.\"karpenter.sh/nodepool\"") $(q "${full}" "${pod} | .tolerations[0] | [.key, .value, .effect] | join(\" \" )")"
  assert_eq "${chart}: optional topology spread reaches the manifest" \
    "1 kubernetes.io/hostname DoNotSchedule" \
    "$(q "${full}" "${pod} | .topologySpreadConstraints[0] | [.maxSkew, .topologyKey, .whenUnsatisfiable] | join(\" \" )")"
}

################################################################################
# ebs-storage (compute/eks/addons)
################################################################################

test_ebs_storage() {
  local chart="ebs-storage"
  local default class_only sc map dep ctr
  default="$(render "${chart}" default --values "$(chart_path "${chart}")/ci/default-values.yaml")"
  class_only="$(render "${chart}" class-only --values "$(chart_path "${chart}")/ci/storage-class-only-values.yaml")"
  sc='.[] | select(.kind == "StorageClass")'
  map='.[] | select(.kind == "MutatingAdmissionPolicy")'
  dep='.[] | select(.kind == "Deployment")'
  ctr="${dep} | .spec.template.spec.containers[0]"

  assert_eq "${chart}: gp3 is the default class and allows volume expansion" \
    "gp3 true true gp3 true WaitForFirstConsumer" \
    "$(q "${default}" "${sc} | [.metadata.name, .metadata.annotations.\"storageclass.kubernetes.io/is-default-class\", .allowVolumeExpansion, .parameters.type, .parameters.encrypted, .volumeBindingMode] | join(\" \")")"
  assert_eq "${chart}: expansion policy and binding render by default" \
    "1 1 Ignore" \
    "$(count "${default}" MutatingAdmissionPolicy) $(count "${default}" MutatingAdmissionPolicyBinding) $(q "${default}" "${map} | .spec.failurePolicy")"
  assert_eq "${chart}: policy only matches StatefulSet updates" \
    "apps statefulsets UPDATE" \
    "$(q "${default}" "${map} | .spec.matchConstraints.resourceRules[0] | [.apiGroups[0], .resources[0], .operations[0]] | join(\" \")")"
  assert_eq "${chart}: requested sizes are recorded before the templates are reverted" \
    "ApplyConfiguration JSONPatch" \
    "$(q "${default}" "${map} | [.spec.mutations[].patchType] | join(\" \")")"
  assert_eq "${chart}: resizer runs kubectl with a busybox shell" \
    "registry.k8s.io/kubectl:v1.36.4 /tools/sh public.ecr.aws/docker/library/busybox:1.37.0-musl" \
    "$(q "${default}" "${ctr} | .image") $(q "${default}" "${ctr} | .command[0]") $(q "${default}" "${dep} | .spec.template.spec.initContainers[0].image")"
  assert_eq "${chart}: resizer may only list StatefulSets and grow claims" \
    "list get,list,patch" \
    "$(q "${default}" '.[] | select(.kind == "ClusterRole") | .rules[0].verbs | join(",")') $(q "${default}" '.[] | select(.kind == "ClusterRole") | .rules[1].verbs | join(",")')"
  assert_eq "${chart}: class-only values render the StorageClass alone" \
    "1 0 0" \
    "$(count "${class_only}" StorageClass) $(count "${class_only}" MutatingAdmissionPolicy) $(count "${class_only}" Deployment)"
}

# run_database_job runs a rendered clickhouse-cluster database Job's script
# against a stub clickhouse-client and prints one sorted line per query it
# sent to a server: "<host> <secure|plain> <query>". The stub answers every
# server's SELECT 1 at once, so the script never waits.
run_database_job() {
  local rendered="$1" label="$2"
  local dir="${WORK_DIR}/database-job-${label}"
  mkdir -p "${dir}/bin"
  cat >"${dir}/bin/clickhouse-client" <<'STUB'
#!/usr/bin/env bash
host="" query="" mode=plain
while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) host="$2"; shift 2 ;;
    --query) query="$2"; shift 2 ;;
    --secure) mode=secure; shift ;;
    *) shift ;;
  esac
done
[[ "${query}" == "SELECT 1" ]] && exit 0
echo "${host} ${mode} ${query}" >>"${DATABASE_JOB_LOG}"
STUB
  chmod +x "${dir}/bin/clickhouse-client"
  # The script writes its TLS client config to /tmp; keep it in the work dir.
  q "${rendered}" '.[] | select(.kind == "Job") | .spec.template.spec.containers[0].command[2]' |
    sed "s#/tmp/client.xml#${dir}/client.xml#g" >"${dir}/job.sh"
  : >"${dir}/queries.log"
  (
    while IFS='=' read -r name value; do
      export "${name}=${value}"
    done < <(q "${rendered}" '.[] | select(.kind == "Job") | .spec.template.spec.containers[0].env[] | select(.value != null) | .name + "=" + .value')
    export CLICKHOUSE_USER=admin CLICKHOUSE_PASSWORD=secret DATABASE_JOB_LOG="${dir}/queries.log"
    PATH="${dir}/bin:${PATH}" bash "${dir}/job.sh" >/dev/null
  )
  sort "${dir}/queries.log"
}

test_clickhouse_cluster() {
  local chart=clickhouse-cluster
  local ci default full minimal prefixed nodes chi chk
  ci="$(chart_path "${chart}")/ci"
  default="$(render "${chart}" default -n analytics -f "${ci}/default-values.yaml")"
  full="$(render "${chart}" full -n analytics -f "${ci}/full-values.yaml")"
  minimal="$(render "${chart}" minimal -n dev -f "${ci}/minimal-values.yaml")"
  prefixed="$(render "${chart}" prefixed -n analytics -f "${ci}/default-values.yaml" --set backup.pathPrefix=team-a/analytics)"
  nodes="$(render "${chart}" nodes -n analytics -f "${ci}/default-values.yaml" --set placement.nodeSpread=required)"
  chi='.[] | select(.kind == "ClickHouseInstallation")'
  chk='.[] | select(.kind == "ClickHouseKeeperInstallation")'

  assert_eq "${chart}: installation uses its own Keeper" \
    "analytics-keeper" \
    "$(q "${default}" "${chi} | .spec.configuration.zookeeper.keeper.name")"
  assert_eq "${chart}: default layout is one shard of two replicas and three Keeper nodes" \
    "1 2 3" \
    "$(q "${default}" "${chi} | .spec.configuration.clusters[0].layout.shardsCount") $(q "${default}" "${chi} | .spec.configuration.clusters[0].layout.replicasCount") $(q "${default}" "${chk} | .spec.configuration.clusters[0].layout.replicasCount")"
  assert_eq "${chart}: passwords come from Secrets, never values" \
    "analytics-admin analytics-writer analytics-reader" \
    "$(q "${default}" "${chi} | .spec.configuration.users[\"admin/password\"].valueFrom.secretKeyRef.name") $(q "${default}" "${chi} | .spec.configuration.users[\"writer/password\"].valueFrom.secretKeyRef.name") $(q "${default}" "${chi} | .spec.configuration.users[\"reader/password\"].valueFrom.secretKeyRef.name")"
  assert_eq "${chart}: writer and reader are scoped to the database" \
    'GRANT SELECT, SHOW, dictGet ON `events`.*' \
    "$(q "${default}" "${chi} | .spec.configuration.users[\"reader/grants/query\"][0]")"
  assert_eq "${chart}: reader limits refuse 0 (unlimited)" \
    "2 1 60" \
    "$(q "${default}" "${chi} | .spec.configuration.profiles[\"reader/readonly\"]") $(q "${default}" "${chi} | .spec.configuration.profiles[\"reader/constraints/max_execution_time/min\"]") $(q "${default}" "${chi} | .spec.configuration.profiles[\"reader/constraints/max_execution_time/max\"]")"
  assert_eq "${chart}: operator grows and keeps volumes" \
    "Operator Retain Operator Retain" \
    "$(q "${default}" "${chi} | .spec.defaults.storageManagement.provisioner") $(q "${default}" "${chi} | .spec.defaults.storageManagement.reclaimPolicy") $(q "${default}" "${chk} | .spec.defaults.storageManagement.provisioner") $(q "${default}" "${chk} | .spec.defaults.storageManagement.reclaimPolicy")"
  assert_eq "${chart}: cold tier points at the bucket's cold prefix" \
    "1" \
    "$(q "${default}" "${chi} | .spec.configuration.files[\"config.d/cold_storage.xml\"] | test(\"https://analytics-clickhouse-example.s3.us-east-2.amazonaws.com/cold/\") | select(.) | 1")"
  assert_eq "${chart}: backup sidecar shares the data volume and writes per installation and shard" \
    "/var/lib/clickhouse backup/clickhouse/{cluster}/{shard}" \
    "$(q "${default}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].volumeMounts[0].mountPath") $(q "${default}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].env[] | select(.name == \"S3_PATH\") | .value")"
  assert_eq "${chart}: a backup run is bounded and fails instead of holding later runs" \
    "0 21900 21600 Forbid" \
    "$(q "${default}" '.[] | select(.kind == "CronJob") | .spec.jobTemplate.spec.backoffLimit') $(q "${default}" '.[] | select(.kind == "CronJob") | .spec.jobTemplate.spec.activeDeadlineSeconds') $(q "${default}" '.[] | select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec.containers[0].env[] | select(.name == "TIMEOUT") | .value') $(q "${default}" '.[] | select(.kind == "CronJob") | .spec.concurrencyPolicy')"
  assert_eq "${chart}: the backup script bounds every request and status polling" \
    "1 1 1" \
    "$(q "${default}" '.[] | select(.kind == "ConfigMap" and .metadata.name == "analytics-backup") | .data["backup.sh"] | test("--max-time 60") | select(.) | 1') $(q "${default}" '.[] | select(.kind == "ConfigMap" and .metadata.name == "analytics-backup") | .data["backup.sh"] | test("deadline") | select(.) | 1') $(q "${default}" '.[] | select(.kind == "ConfigMap" and .metadata.name == "analytics-backup") | .data["backup.sh"] | test("status_errors\" -ge 20") | select(.) | 1')"
  assert_eq "${chart}: a backup path prefix keeps installations apart in a shared bucket" \
    "backup/team-a/analytics/{cluster}/{shard} backup-object-disks/team-a/analytics/{cluster}/{shard}" \
    "$(q "${prefixed}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].env[] | select(.name == \"S3_PATH\") | .value") $(q "${prefixed}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].env[] | select(.name == \"S3_OBJECT_DISK_PATH\") | .value")"
  assert_eq "${chart}: by default replicas of a shard and Keeper nodes prefer separate nodes, so two nodes are enough" \
    "kubernetes.io/hostname clickhouse.altinity.com/shard  kubernetes.io/hostname " \
    "$(q "${default}" "${chi} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].podAffinityTerm.topologyKey") $(q "${default}" "${chi} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].podAffinityTerm.matchLabelKeys[0]") $(q "${default}" "${chi} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution") $(q "${default}" "${chk} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].podAffinityTerm.topologyKey") $(q "${default}" "${chk} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution")"
  assert_eq "${chart}: required node spread never puts them on one node" \
    "kubernetes.io/hostname clickhouse.altinity.com/shard  kubernetes.io/hostname " \
    "$(q "${nodes}" "${chi} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey") $(q "${nodes}" "${chi} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].matchLabelKeys[0]") $(q "${nodes}" "${chi} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution") $(q "${nodes}" "${chk} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey") $(q "${nodes}" "${chk} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution")"
  assert_eq "${chart}: required zone spread keeps them in separate zones and still prefers separate nodes" \
    "topology.kubernetes.io/zone topology.kubernetes.io/zone kubernetes.io/hostname" \
    "$(q "${full}" "${chi} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey") $(q "${full}" "${chk} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[0].topologyKey") $(q "${full}" "${chk} | .spec.templates.podTemplates[0].spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].podAffinityTerm.topologyKey")"
  assert_eq "${chart}: replicas of a shard spread across zones and never share a node" \
    "ScheduleAnyway DoNotSchedule clickhouse.altinity.com/shard" \
    "$(q "${default}" "${chi} | .spec.templates.podTemplates[0].spec.topologySpreadConstraints[0].whenUnsatisfiable") $(q "${default}" "${chi} | .spec.templates.podTemplates[0].spec.topologySpreadConstraints[1].whenUnsatisfiable") $(q "${default}" "${chi} | .spec.templates.podTemplates[0].spec.topologySpreadConstraints[0].matchLabelKeys[0]")"
  assert_eq "${chart}: defaults render a backup CronJob and a database Job, nothing optional" \
    "1 1 0 0 0 0 0" \
    "$(count "${default}" CronJob) $(count "${default}" Job) $(count "${default}" NetworkPolicy) $(count "${default}" PodMonitor) $(count "${default}" NodePool) $(count "${default}" PriorityClass) $(count "${default}" Deployment)"

  assert_eq "${chart}: required zone spread refuses a second replica in a zone" \
    "DoNotSchedule" \
    "$(q "${full}" "${chi} | .spec.templates.podTemplates[0].spec.topologySpreadConstraints[0].whenUnsatisfiable")"
  assert_eq "${chart}: dedicated pool pins and tolerates" \
    "analytics-analytics-clickhouse clickhouse.ravion.com/dedicated" \
    "$(q "${full}" "${chi} | .spec.templates.podTemplates[0].spec.nodeSelector[\"karpenter.sh/nodepool\"]") $(q "${full}" "${chk} | .spec.templates.podTemplates[0].spec.tolerations[0].key")"
  assert_eq "${chart}: optional resources render when enabled" \
    "2 3 1 1 1" \
    "$(count "${full}" NetworkPolicy) $(count "${full}" PodMonitor) $(count "${full}" NodePool) $(count "${full}" PriorityClass) $(count "${full}" Deployment)"
  assert_eq "${chart}: allowed namespaces reach only HTTP and native" \
    "apps,jobs 8123,9000" \
    "$(q "${full}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[3].from[0].namespaceSelector.matchExpressions[0].values | join(",")') $(q "${full}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[3].ports | map(.port) | join(",")')"
  assert_eq "${chart}: Atomic database is created with the Atomic engine" \
    "Atomic" \
    "$(q "${full}" '.[] | select(.kind == "Job") | .spec.template.spec.containers[0].env[] | select(.name == "ENGINE") | .value')"
  # ON CLUSTER reaches only the servers the receiving one lists at that
  # moment, so the job creates the database on each replica's own Service,
  # whose name the server certificate covers.
  local db_script
  db_script="$(q "${default}" '.[] | select(.kind == "Job") | .spec.template.spec.containers[0].command[2]')"
  assert_eq "${chart}: database job creates the database on each replica, not ON CLUSTER" \
    "0 1 1 analytics main 1 2" \
    "$(grep -c "ON CLUSTER '" <<<"${db_script}") $(grep -c 'host="chi-${INSTALLATION}-${CLUSTER}-${shard}-${replica}"' <<<"${db_script}") $(grep -c -- '--host "$host"' <<<"${db_script}") $(q "${default}" '.[] | select(.kind == "Job") | .spec.template.spec.containers[0].env[] | select(.name == "INSTALLATION") | .value') $(q "${default}" '.[] | select(.kind == "Job") | .spec.template.spec.containers[0].env[] | select(.name == "CLUSTER") | .value') $(q "${default}" '.[] | select(.kind == "Job") | .spec.template.spec.containers[0].env[] | select(.name == "SHARDS") | .value') $(q "${default}" '.[] | select(.kind == "Job") | .spec.template.spec.containers[0].env[] | select(.name == "REPLICAS") | .value')"

  local replicated="CREATE DATABASE IF NOT EXISTS \`events\` ENGINE = Replicated('/clickhouse/databases/events', '{shard}', '{replica}')"
  assert_eq "${chart}: database job creates a Replicated database on each replica of a shard" \
    "chi-analytics-main-0-0 plain ${replicated}
chi-analytics-main-0-1 plain ${replicated}" \
    "$(run_database_job "${default}" default)"
  assert_eq "${chart}: database job creates an Atomic database on every replica of every shard" \
    "$(for s in 0 1; do for r in 0 1 2; do echo "chi-analytics-main-${s}-${r} plain CREATE DATABASE IF NOT EXISTS \`events\` ENGINE = Atomic"; done; done)" \
    "$(run_database_job "${full}" full)"

  assert_eq "${chart}: without a bucket there is no backup, cold tier or database job" \
    "0 0  1" \
    "$(count "${minimal}" CronJob) $(count "${minimal}" Job) $(q "${minimal}" "${chi} | .spec.configuration.files") $(q "${minimal}" "${chi} | .spec.templates.podTemplates[0].spec.containers | length")"

  local tls keep_plain
  tls="$(render "${chart}" tls -n analytics -f "${ci}/tls-values.yaml")"
  keep_plain="$(render "${chart}" tls-plain -n analytics -f "${ci}/full-values.yaml" --set tls.enabled=true)"
  assert_eq "${chart}: with TLS the database job reaches every replica over TLS" \
    "$(for s in 0 1; do for r in 0 1; do echo "chi-analytics-main-${s}-${r} secure ${replicated}"; done; done)" \
    "$(run_database_job "${tls}" tls)"

  assert_eq "${chart}: TLS off renders no certificates, service template or cluster security" \
    "0 0  " \
    "$(count "${default}" Certificate) $(count "${default}" Issuer) $(q "${default}" "${chi} | .spec.templates.serviceTemplates") $(q "${default}" "${chi} | .spec.configuration.clusters[0].security")"
  assert_eq "${chart}: TLS opens 9440 and 8443 and marks the cluster secure" \
    "9440 8443 yes" \
    "$(q "${tls}" "${chi} | .spec.configuration.settings.tcp_port_secure") $(q "${tls}" "${chi} | .spec.configuration.settings.https_port") $(q "${tls}" "${chi} | .spec.configuration.clusters[0].secure")"
  assert_eq "${chart}: the operator verifies the servers against the certificate Secret's CA" \
    "Strict analytics-server-tls ca.crt" \
    "$(q "${tls}" "${chi} | .spec.configuration.clusters[0].security.clickhouse.tls.verify") $(q "${tls}" "${chi} | .spec.configuration.clusters[0].security.clickhouse.tls.rootCASecretRef.name") $(q "${tls}" "${chi} | .spec.configuration.clusters[0].security.clickhouse.tls.rootCASecretRef.key")"
  assert_eq "${chart}: openSSL serves the mounted certificate and trusts the CA as a client" \
    "1 1" \
    "$(q "${tls}" "${chi} | .spec.configuration.files[\"config.d/tls.xml\"] | test(\"<certificateFile>/etc/clickhouse-server/tls/tls.crt</certificateFile>\") | select(.) | 1") $(q "${tls}" "${chi} | .spec.configuration.files[\"config.d/tls.xml\"] | test(\"<caConfig>/etc/clickhouse-server/tls/ca.crt</caConfig>\") | select(.) | 1")"
  assert_eq "${chart}: TLS keeps the cold tier config beside it" \
    "1" \
    "$(q "${tls}" "${chi} | .spec.configuration.files | has(\"config.d/cold_storage.xml\") | select(.) | 1")"
  assert_eq "${chart}: certificate Secret is mounted as a directory in the server and backup sidecar" \
    "analytics-server-tls /etc/clickhouse-server/tls /etc/clickhouse-server/tls" \
    "$(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.volumes[] | select(.name == \"tls\") | .secret.secretName") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[0].volumeMounts[] | select(.name == \"tls\") | .mountPath") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].volumeMounts[] | select(.name == \"tls\") | .mountPath")"
  assert_eq "${chart}: backup sidecar reaches the server over TLS on 9440" \
    "9440 true /etc/clickhouse-server/tls/ca.crt" \
    "$(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].env[] | select(.name == \"CLICKHOUSE_PORT\") | .value") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].env[] | select(.name == \"CLICKHOUSE_SECURE\") | .value") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].env[] | select(.name == \"CLICKHOUSE_TLS_CA\") | .value")"
  assert_eq "${chart}: backup sidecar serves its API over HTTPS and restarts after a renewal" \
    "true /etc/clickhouse-server/tls/tls.crt 1 1" \
    "$(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].env[] | select(.name == \"API_SECURE\") | .value") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].env[] | select(.name == \"API_CERTIFICATE_FILE\") | .value") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].livenessProbe.exec.command[2] | test(\"-nt /tmp/started\") | select(.) | 1") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[1].command[2] | test(\"touch /tmp/started\") | select(.) | 1")"
  assert_eq "${chart}: backup job calls the API over HTTPS with only the CA mounted" \
    "https --cacert /tls/ca.crt ca.crt" \
    "$(q "${tls}" '.[] | select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec.containers[0].env[] | select(.name == "SCHEME") | .value') $(q "${tls}" '.[] | select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec.containers[0].env[] | select(.name == "CURL_TLS") | .value') $(q "${tls}" '.[] | select(.kind == "CronJob") | .spec.jobTemplate.spec.template.spec.volumes[] | select(.name == "tls-ca") | .secret.items | map(.key) | join(",")')"
  assert_eq "${chart}: closing plaintext marks the cluster insecure no and drops 8123 and 9000 from the Service" \
    "no clickhouse 8443,9440 None" \
    "$(q "${tls}" "${chi} | .spec.configuration.clusters[0].insecure") $(q "${tls}" "${chi} | .spec.defaults.templates.serviceTemplate") $(q "${tls}" "${chi} | .spec.templates.serviceTemplates[0].spec.ports | map(.port) | join(\",\")") $(q "${tls}" "${chi} | .spec.templates.serviceTemplates[0].spec.clusterIP")"
  assert_eq "${chart}: internal TLS moves replication to interserver HTTPS on 9010 named after each replica's Service" \
    "_removed_ 9010 9010 chi-analytics-main-\$(CLICKHOUSE_SHARD)-\$(CLICKHOUSE_REPLICA) 1" \
    "$(q "${tls}" "${chi} | .spec.configuration.settings.interserver_http_port") $(q "${tls}" "${chi} | .spec.configuration.settings.interserver_https_port") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[0].ports[] | select(.name == \"interserver-tls\") | .containerPort") $(q "${tls}" "${chi} | .spec.templates.podTemplates[0].spec.containers[0].env[] | select(.name == \"CLICKHOUSE_INTERSERVER_HOST\") | .value") $(q "${tls}" "${chi} | .spec.configuration.files[\"config.d/interserver_tls.xml\"] | test(\"from_env=.CLICKHOUSE_INTERSERVER_HOST.\") | select(.) | 1")"
  assert_eq "${chart}: internal TLS points ClickHouse at each Keeper node's TLS client port" \
    "3 chk-analytics-keeper-keeper-0-2-client 2281 yes " \
    "$(q "${tls}" "${chi} | .spec.configuration.zookeeper.nodes | length") $(q "${tls}" "${chi} | .spec.configuration.zookeeper.nodes[2].host") $(q "${tls}" "${chi} | .spec.configuration.zookeeper.nodes[0].port") $(q "${tls}" "${chi} | .spec.configuration.zookeeper.nodes[0].secure") $(q "${tls}" "${chi} | .spec.configuration.zookeeper.keeper")"
  assert_eq "${chart}: internal TLS runs Keeper secure with the mounted certificate" \
    "yes analytics-server-tls 1" \
    "$(q "${tls}" "${chk} | .spec.configuration.clusters[0].secure") $(q "${tls}" "${chk} | .spec.templates.podTemplates[0].spec.volumes[0].secret.secretName") $(q "${tls}" "${chk} | .spec.configuration.files[\"config.d/tls.xml\"] | test(\"<caConfig>/etc/clickhouse-server/tls/ca.crt</caConfig>\") | select(.) | 1")"
  assert_eq "${chart}: client namespaces reach only the TLS ports once plaintext is closed" \
    "8443,9440 8443,9440" \
    "$(q "${tls}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[0].ports | map(.port) | join(",")') $(q "${tls}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[3].ports | map(.port) | join(",")')"
  assert_eq "${chart}: replicas reach each other only on interserver HTTPS, and 7171 only from the backup job and the operator" \
    "9010 backup analytics-operator 7171" \
    "$(q "${tls}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[1].ports[0].port') $(q "${tls}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[2].from[0].podSelector.matchLabels["app.kubernetes.io/component"]') $(q "${tls}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[2].from[1].podSelector.matchLabels["app.kubernetes.io/instance"]') $(q "${tls}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[2].ports[0].port')"
  assert_eq "${chart}: with internal TLS ClickHouse reaches Keeper only on 2281, the operator on both client ports" \
    "2281 2181,2281" \
    "$(q "${tls}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-keeper") | .spec.ingress[1].ports | map(.port) | join(",")') $(q "${tls}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-keeper") | .spec.ingress[2].ports | map(.port) | join(",")')"
  assert_eq "${chart}: without internal TLS replication stays on 9009 and Keeper is found by reference" \
    "9009 analytics-keeper 8123,9000,8443,9440" \
    "$(q "${keep_plain}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "analytics-clickhouse") | .spec.ingress[1].ports[0].port') $(q "${keep_plain}" "${chi} | .spec.configuration.zookeeper.keeper.name") $(q "${keep_plain}" "${chi} | .spec.templates.serviceTemplates[0].spec.ports | map(.port) | join(\",\")")"
}

test_clickhouse_secrets() {
  local chart=clickhouse-secrets
  local ci default store tls issuer secret_ca
  ci="$(chart_path "${chart}")/ci"
  default="$(render "${chart}" default -f "${ci}/default-values.yaml")"
  store="$(render "${chart}" store -f "${ci}/cluster-store-values.yaml")"
  tls="$(render "${chart}" tls -n analytics -f "${ci}/tls-values.yaml")"
  issuer="$(render "${chart}" tls-issuer -n analytics -f "${ci}/tls-issuer-values.yaml")"
  secret_ca="$(render "${chart}" tls-secret -n analytics -f "${ci}/tls-values.yaml" --set tls.caSource=secret --set tls.caSecretName=corp-ca)"

  assert_eq "${chart}: one ExternalSecret per user through a namespaced SecretStore" \
    "1 2 SecretStore" \
    "$(count "${default}" SecretStore) $(count "${default}" ExternalSecret) $(q "${default}" '.[] | select(.kind == "ExternalSecret") | .spec.secretStoreRef.kind' | head -1)"
  assert_eq "${chart}: Secrets survive their ExternalSecret" \
    "Retain" \
    "$(q "${default}" '.[] | select(.kind == "ExternalSecret") | .spec.target.deletionPolicy' | head -1)"
  assert_eq "${chart}: a named ClusterSecretStore is used, not created" \
    "0 ClusterSecretStore shared-aws-secrets" \
    "$(count "${store}" SecretStore) $(q "${store}" '.[] | select(.kind == "ExternalSecret") | .spec.secretStoreRef.kind') $(q "${store}" '.[] | select(.kind == "ExternalSecret") | .spec.secretStoreRef.name')"
  assert_eq "${chart}: TLS off renders no certificates" \
    "0 0 0" \
    "$(count "${default}" Certificate) $(count "${default}" Issuer) $(q "${default}" '[.[] | select(.kind == "Job" and .metadata.labels["app.kubernetes.io/component"] == "tls")] | length')"
  assert_eq "${chart}: self-signed CA bootstraps a CA Issuer that signs the server certificate" \
    "2 2 analytics-ca-bootstrap analytics-ca" \
    "$(count "${tls}" Certificate) $(count "${tls}" Issuer) $(q "${tls}" '.[] | select(.kind == "Certificate" and .spec.isCA) | .spec.issuerRef.name') $(q "${tls}" '.[] | select(.kind == "Certificate" and .metadata.name == "analytics-server-tls") | .spec.issuerRef.name')"
  assert_eq "${chart}: server certificate takes its names from the values, the first as common name" \
    "clickhouse-analytics.analytics.svc.cluster.local 3 server auth" \
    "$(q "${tls}" '.[] | select(.kind == "Certificate" and .metadata.name == "analytics-server-tls") | .spec.commonName') $(q "${tls}" '.[] | select(.kind == "Certificate" and .metadata.name == "analytics-server-tls") | .spec.dnsNames | length') $(q "${tls}" '.[] | select(.kind == "Certificate" and .metadata.name == "analytics-server-tls") | .spec.usages[1]')"
  assert_eq "${chart}: a hook job holds the release until the certificate Secret exists" \
    "post-install,post-upgrade analytics-server-tls" \
    "$(q "${tls}" '.[] | select(.kind == "Job" and .metadata.labels["app.kubernetes.io/component"] == "tls") | .metadata.annotations["helm.sh/hook"]') $(q "${tls}" '.[] | select(.kind == "Job" and .metadata.labels["app.kubernetes.io/component"] == "tls") | .spec.template.spec.volumes[0].secret.secretName')"
  assert_eq "${chart}: a hook job holds the release until every Secret holds the expected version" \
    "post-install,post-upgrade 2 secret_version 1" \
    "$(q "${default}" '.[] | select(.kind == "Job" and .metadata.name == "test-release-synced") | .metadata.annotations["helm.sh/hook"]') $(q "${default}" '.[] | select(.kind == "Job" and .metadata.name == "test-release-synced") | .spec.template.spec.volumes | length') $(q "${default}" '.[] | select(.kind == "Job" and .metadata.name == "test-release-synced") | .spec.template.spec.volumes[0].secret.items[0].key') $(q "${default}" '.[] | select(.kind == "Job" and .metadata.name == "test-release-synced") | .spec.template.spec.containers[0].env[] | select(.name == "EXPECTED") | .value')"
  assert_eq "${chart}: an existing issuer signs the server certificate with no CA of its own" \
    "1 0 private-ca AWSPCAClusterIssuer awspca.cert-manager.io" \
    "$(count "${issuer}" Certificate) $(count "${issuer}" Issuer) $(q "${issuer}" '.[] | select(.kind == "Certificate") | .spec.issuerRef.name') $(q "${issuer}" '.[] | select(.kind == "Certificate") | .spec.issuerRef.kind') $(q "${issuer}" '.[] | select(.kind == "Certificate") | .spec.issuerRef.group')"
  assert_eq "${chart}: an existing CA secret backs the chart's CA Issuer" \
    "1 1 corp-ca" \
    "$(count "${secret_ca}" Certificate) $(count "${secret_ca}" Issuer) $(q "${secret_ca}" '.[] | select(.kind == "Issuer") | .spec.ca.secretName')"

  expect_template_failure "${chart}" "${chart}: rejects an unknown CA source" \
    -f "${ci}/tls-values.yaml" --set tls.caSource=acme
  expect_template_failure "${chart}" "${chart}: rejects the issuer CA source without an issuer name" \
    -f "${ci}/tls-values.yaml" --set tls.caSource=issuer
  expect_template_failure "${chart}" "${chart}: rejects a certificate without names" \
    -f "${ci}/tls-values.yaml" --set tls.dnsNames=null
}

################################################################################
# temporal-resources (compute/eks/temporal)
################################################################################

test_temporal_resources() {
  local chart="temporal-resources"
  local default full existing issuer secret_ca deploy jwks
  default="$(render "${chart}" default --values "$(chart_path "${chart}")/ci/default-values.yaml")"
  full="$(render "${chart}" full --values "$(chart_path "${chart}")/ci/full-values.yaml")"
  existing="$(render "${chart}" existing --values "$(chart_path "${chart}")/ci/existing-secret-values.yaml")"
  issuer="$(render "${chart}" issuer --values "$(chart_path "${chart}")/ci/issuer-ca-values.yaml")"
  secret_ca="$(render "${chart}" secret-ca --values "$(chart_path "${chart}")/ci/secret-ca-values.yaml")"
  deploy='.[] | select(.kind == "Deployment" and .metadata.name == "temporal-metrics") | .spec.template.spec'
  jwks='.[] | select(.kind == "Deployment" and .metadata.name == "temporal-jwks") | .spec.template.spec'

  assert_eq "${chart}: defaults render the password ExternalSecret and the RDS CA bundle only" \
    "1 1 0 0 0" \
    "$(count "${default}" ExternalSecret) $(count "${default}" ConfigMap) $(count "${default}" NetworkPolicy) $(count "${default}" Certificate) $(count "${default}" Deployment)"
  assert_eq "${chart}: the ExternalSecret reads the password key of the given secret" \
    "temporal-db password arn:aws:secretsmanager:us-east-1:123456789012:secret:example-db-AbCdEf password" \
    "$(q "${default}" '.[] | select(.kind == "ExternalSecret") | [.spec.target.name, .spec.data[0].secretKey, .spec.data[0].remoteRef.key, .spec.data[0].remoteRef.property] | join(" ")')"
  assert_eq "${chart}: the CA bundle ships the RDS certificates" \
    "true" \
    "$(q "${default}" '.[] | select(.kind == "ConfigMap") | .data."rds-global-bundle.pem" | test("BEGIN CERTIFICATE")')"
  assert_eq "${chart}: an existing Secret renders nothing" \
    "0" "$(q "${existing}" 'length')"
  expect_template_failure "${chart}" "${chart}: the ExternalSecret requires a secret" \
    --set database.externalSecret.remoteSecretName=
  assert_eq "${chart}: TLS issues a CA and two leaf certificates from a namespaced Issuer" \
    "3 2 temporal-ca" \
    "$(count "${full}" Certificate) $(count "${full}" Issuer) $(q "${full}" '.[] | select(.kind == "Certificate" and .metadata.name == "temporal-frontend-tls") | .spec.issuerRef.name')"
  assert_eq "${chart}: leaf certificates carry server and client auth" \
    "server auth,client auth" \
    "$(q "${full}" '.[] | select(.kind == "Certificate" and .metadata.name == "temporal-internode-tls") | [.spec.usages[2], .spec.usages[3]] | join(",")')"
  expect_template_failure "${chart}" "${chart}: TLS requires certificate names" \
    --set tls.enabled=true
  assert_eq "${chart}: the NodePool is on-demand, tainted and never expires nodes" \
    "on-demand ravion.com/dedicated Never 1" \
    "$(q "${full}" '.[] | select(.kind == "NodePool") | [(.spec.template.spec.requirements[] | select(.key == "karpenter.sh/capacity-type") | .values[0]), .spec.template.spec.taints[0].key, .spec.template.spec.expireAfter, .spec.disruption.budgets[0].nodes] | join(" ")')"
  assert_eq "${chart}: network policies select only the Temporal release and the key server" \
    "5 temporal" \
    "$(count "${full}" NetworkPolicy) $(q "${full}" '[.[] | select(.kind == "NetworkPolicy" and .metadata.name != "temporal-jwks") | .spec.podSelector.matchLabels."app.kubernetes.io/instance"] | unique | join(",")')"
  assert_eq "${chart}: listed client namespaces and CIDRs reach the frontend and Web UI" \
    "apps 10.0.0.0/16" \
    "$(q "${full}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "temporal-frontend") | .spec.ingress[0].from[0].namespaceSelector.matchLabels."kubernetes.io/metadata.name"') $(q "${full}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "temporal-web") | .spec.ingress[0].from[1].ipBlock.cidr')"
  assert_eq "${chart}: the metrics forwarder runs non-root on the dedicated nodes" \
    "true true temporal temporal-critical" \
    "$(q "${full}" "${deploy} | .securityContext.runAsNonRoot") $(q "${full}" "${deploy} | .containers[0].securityContext.readOnlyRootFilesystem") $(q "${full}" "${deploy} | .nodeSelector.\"karpenter.sh/nodepool\"") $(q "${full}" "${deploy} | .priorityClassName")"
  expect_template_failure "${chart}" "${chart}: the metrics forwarder requires an endpoint" \
    --values "$(chart_path "${chart}")/ci/default-values.yaml" --set metrics.otlp.enabled=true

  # Certificate authority choices.
  assert_eq "${chart}: an existing issuer signs the leaves, with no CA or Issuer created" \
    "2 0 example-pca AWSPCAClusterIssuer awspca.cert-manager.io" \
    "$(count "${issuer}" Certificate) $(count "${issuer}" Issuer) $(q "${issuer}" '.[] | select(.kind == "Certificate" and .metadata.name == "temporal-frontend-tls") | [.spec.issuerRef.name, .spec.issuerRef.kind, .spec.issuerRef.group] | join(" ")')"
  assert_eq "${chart}: an existing CA Secret backs the module's Issuer" \
    "2 1 my-ca-key-pair temporal-ca" \
    "$(count "${secret_ca}" Certificate) $(count "${secret_ca}" Issuer) $(q "${secret_ca}" '.[] | select(.kind == "Issuer") | .spec.ca.secretName') $(q "${secret_ca}" '.[] | select(.kind == "Certificate" and .metadata.name == "temporal-frontend-tls") | .spec.issuerRef.name')"
  expect_template_failure "${chart}" "${chart}: an issuer CA requires an issuer name" \
    --values "$(chart_path "${chart}")/ci/issuer-ca-values.yaml" --set tls.issuerRef.name=

  # JWT key server.
  assert_eq "${chart}: the key server serves the synced JWKS non-root and read-only" \
    "jwks.json temporal-jwks true true" \
    "$(q "${full}" '.[] | select(.kind == "ExternalSecret" and .metadata.name == "temporal-jwks") | .spec.data[0].secretKey') $(q "${full}" "${jwks} | .volumes[0].secret.secretName") $(q "${full}" "${jwks} | .securityContext.runAsNonRoot") $(q "${full}" "${jwks} | .containers[0].securityContext.readOnlyRootFilesystem")"
  assert_eq "${chart}: only the Temporal release reaches the key server" \
    "temporal" \
    "$(q "${full}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "temporal-jwks") | .spec.ingress[0].from[0].podSelector.matchLabels."app.kubernetes.io/instance"')"
  expect_template_failure "${chart}" "${chart}: the key server requires a secret" \
    --values "$(chart_path "${chart}")/ci/default-values.yaml" --set jwks.enabled=true

  # Secrets for the frontend, the server pods and the Web UI.
  assert_eq "${chart}: frontend environment, server files and the OIDC client are synced" \
    "CLAIM_MAPPER_SETTING:setting file-0: TEMPORAL_AUTH_CLIENT_ID:client_id,TEMPORAL_AUTH_CLIENT_SECRET:client_secret" \
    "$(q "${full}" '.[] | select(.kind == "ExternalSecret" and .metadata.name == "temporal-frontend-env") | [.spec.data[] | .secretKey + ":" + (.remoteRef.property // "")] | join(",")') $(q "${full}" '.[] | select(.kind == "ExternalSecret" and .metadata.name == "temporal-server-files") | [.spec.data[] | .secretKey + ":" + (.remoteRef.property // "")] | join(",")') $(q "${full}" '.[] | select(.kind == "ExternalSecret" and .metadata.name == "temporal-web-oidc") | [.spec.data[] | .secretKey + ":" + .remoteRef.property] | join(",")')"
  expect_template_failure "${chart}" "${chart}: OIDC requires a client secret" \
    --values "$(chart_path "${chart}")/ci/default-values.yaml" --set webOidc.enabled=true

  # Exposure.
  assert_eq "${chart}: the frontend NLB is internal, IP-targeted, client-preserving and source-limited" \
    "service.k8s.aws/nlb internal ip preserve_client_ip.enabled=true 10.10.0.0/16 frontend" \
    "$(q "${full}" '.[] | select(.kind == "Service" and .metadata.name == "temporal-frontend-nlb") | [.spec.loadBalancerClass, .metadata.annotations."service.beta.kubernetes.io/aws-load-balancer-scheme", .metadata.annotations."service.beta.kubernetes.io/aws-load-balancer-nlb-target-type", .metadata.annotations."service.beta.kubernetes.io/aws-load-balancer-target-group-attributes", .spec.loadBalancerSourceRanges[0], .spec.selector."app.kubernetes.io/component"] | join(" ")')"
  expect_template_failure "${chart}" "${chart}: the NLB requires source ranges" \
    --values "$(chart_path "${chart}")/ci/default-values.yaml" --set frontendNlb.enabled=true
  assert_eq "${chart}: the frontend is a tagged tailnet device on port 7233" \
    "tailscale workflows-grpc tag:workflows-grpc 7233" \
    "$(q "${full}" '.[] | select(.kind == "Service" and .metadata.name == "temporal-frontend-tailscale") | [.spec.loadBalancerClass, .metadata.annotations."tailscale.com/hostname", .metadata.annotations."tailscale.com/tags", .spec.ports[0].port] | join(" ")')"
  assert_eq "${chart}: the Web UI is a tagged Tailscale Ingress with HTTPS" \
    "tailscale temporal temporal-web tag:workflows-ui" \
    "$(q "${full}" '.[] | select(.kind == "Ingress") | [.spec.ingressClassName, .spec.tls[0].hosts[0], .spec.defaultBackend.service.name, .metadata.annotations."tailscale.com/tags"] | join(" ")')"
  assert_eq "${chart}: the NLB's sources reach the frontend through the network policy" \
    "10.10.0.0/16,10.0.1.0/24" \
    "$(q "${full}" '.[] | select(.kind == "NetworkPolicy" and .metadata.name == "temporal-frontend") | [.spec.ingress[0].from[] | select(.ipBlock) | .ipBlock.cidr] | join(",")')"
}

################################################################################

for chart in "${CHARTS[@]}"; do
  printf '\n==> %s\n' "${chart}"
  lint_chart "${chart}"
  case "${chart}" in
    rvn-eks-web) test_rvn_eks_web ;;
    rvn-eks-worker) test_rvn_eks_worker ;;
    rvn-eks-cron) test_rvn_eks_cron ;;
    rvn-aks-web) test_rvn_aks_web ;;
    rvn-aks-worker) test_rvn_aks_worker ;;
    rvn-aks-cron) test_rvn_aks_cron ;;
    karpenter-resources) test_karpenter_resources ;;
    warm-capacity) test_warm_capacity ;;
    ebs-storage) test_ebs_storage ;;
    thanos) test_thanos ;;
    statefulset-volume-migration) test_statefulset_volume_migration ;;
    temporal-resources) test_temporal_resources ;;
    clickhouse-cluster) test_clickhouse_cluster ;;
    clickhouse-secrets) test_clickhouse_secrets ;;
    *)
      echo "unknown chart: ${chart}" >&2
      exit 1
      ;;
  esac
done

printf '\n%d passed, %d failed\n' "${PASS}" "${FAIL}"
[[ "${FAIL}" -eq 0 ]]
