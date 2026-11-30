{{/*
Shared helpers for the rvn-eks-* Ravion application charts.

This file is intentionally duplicated (with the chart-name prefix rewritten)
across rvn-eks-web, rvn-eks-worker and rvn-eks-cron. The charts are fetched
individually by path from a clone of this repository, so each one must be
self-contained: a shared library chart would require `helm dependency update`
at deploy time, which the Ravion runner does not perform.
*/}}

{{/* Base name, truncated to the 63-char label limit. */}}
{{- define "rvn-eks-cron.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Fully qualified release name. */}}
{{- define "rvn-eks-cron.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "rvn-eks-cron.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Selector labels. Immutable across upgrades — never add anything volatile. */}}
{{- define "rvn-eks-cron.selectorLabels" -}}
app.kubernetes.io/name: {{ include "rvn-eks-cron.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "rvn-eks-cron.labels" -}}
helm.sh/chart: {{ include "rvn-eks-cron.chart" . }}
{{ include "rvn-eks-cron.selectorLabels" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: ravion
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/*
Service account name. EKS Pod Identity associates an IAM role with a service
account by NAMESPACE + NAME, so this must be stable and configurable; no IRSA
role-arn annotation is emitted.
*/}}
{{- define "rvn-eks-cron.serviceAccountName" -}}
{{- default (include "rvn-eks-cron.fullname" .) .Values.serviceAccount.name -}}
{{- end -}}

{{/* Name of the Kubernetes Secret materialized by the ExternalSecret. */}}
{{- define "rvn-eks-cron.secretName" -}}
{{- printf "%s-secrets" (include "rvn-eks-cron.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Container image reference. A digest, when supplied, wins over the tag. */}}
{{- define "rvn-eks-cron.image" -}}
{{- $repository := required "image.repository is required" .Values.image.repository -}}
{{- if .Values.image.digest -}}
{{- printf "%s@%s" $repository .Values.image.digest -}}
{{- else -}}
{{- printf "%s:%s" $repository (required "image.tag or image.digest is required" .Values.image.tag) -}}
{{- end -}}
{{- end -}}

{{/*
Container env. Plain values first, then one secretKeyRef per ravion.secrets
entry. secretKeyRef (rather than envFrom) is deliberate: it fails the pod
closed if the ExternalSecret has not yet materialized the key, instead of
silently starting the container with the variable unset.
*/}}
{{- define "rvn-eks-cron.env" -}}
{{- range .Values.env }}
- name: {{ .name }}
  value: {{ .value | quote }}
{{- end }}
{{- range .Values.ravion.secrets }}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ include "rvn-eks-cron.secretName" $ }}
      key: {{ .name }}
{{- end }}
{{- end -}}

{{/*
A Kubernetes resource quantity as a number of base units (cores, bytes), for
comparing two quantities. Reads what Kubernetes accepts: a decimal number with
an optional SI suffix (n u m k M G T P E), binary suffix (Ki Mi Gi Ti Pi Ei)
or decimal exponent (e3, E-2). Prints nothing for anything else, so a value
this cannot read is left for Kubernetes to validate rather than rejected here.

The digits are scaled with sprig's decimal arithmetic, so one quantity written
two ways (1Gi and 1024Mi, 0.5 and 500m) compares equal.
*/}}
{{- define "rvn-eks-cron.quantity" -}}
{{- $raw := toString . | trim -}}
{{- if regexMatch `^\+?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+|[KMGTPE]i|[numkMGTPE])?$` $raw -}}
  {{- $number := regexReplaceAll `^\+?([0-9.]+).*$` $raw "${1}" -}}
  {{- $suffix := regexReplaceAll `^\+?[0-9.]+` $raw "" -}}
  {{- $parts := splitList "." $number -}}
  {{- $fraction := "" -}}
  {{- if gt (len $parts) 1 -}}
    {{- $fraction = index $parts 1 -}}
  {{- end -}}
  {{- $value := float64 (printf "%s%s" (index $parts 0) $fraction) -}}
  {{- $exponent := sub 0 (len $fraction) -}}
  {{- $binary := 0 -}}
  {{- if regexMatch `^[eE][+-]?[0-9]+$` $suffix -}}
    {{- $exponent = add $exponent (atoi (trimPrefix "+" (substr 1 (len $suffix) $suffix))) -}}
  {{- else if hasSuffix "i" $suffix -}}
    {{- $binary = get (dict "Ki" 1 "Mi" 2 "Gi" 3 "Ti" 4 "Pi" 5 "Ei" 6) $suffix -}}
  {{- else -}}
    {{- $exponent = add $exponent (get (dict "" 0 "n" -9 "u" -6 "m" -3 "k" 3 "M" 6 "G" 9 "T" 12 "P" 15 "E" 18) $suffix) -}}
  {{- end -}}
  {{- range until (int $binary) -}}
    {{- $value = mulf $value 1024 -}}
  {{- end -}}
  {{- $scale := 1.0 -}}
  {{- range until (ternary (int $exponent) (sub 0 $exponent | int) (ge (int $exponent) 0)) -}}
    {{- $scale = mulf $scale 10 -}}
  {{- end -}}
  {{- ternary (mulf $value $scale) (divf $value $scale) (ge (int $exponent) 0) -}}
{{- end -}}
{{- end -}}

{{/*
Fails the render when a container's request for a resource is larger than its
limit. The Kubernetes API rejects such a pod spec at apply time, after the
release has started upgrading; failing here reports it before anything is
sent to the cluster. Only resources set in both requests and limits are
compared. Usage: include "rvn-eks-cron.validateResources" .Values.resources
*/}}
{{- define "rvn-eks-cron.validateResources" -}}
{{- $resources := . | default dict -}}
{{- $requests := $resources.requests | default dict -}}
{{- $limits := $resources.limits | default dict -}}
{{- range $name, $request := $requests -}}
  {{- if hasKey $limits $name -}}
    {{- $limit := index $limits $name -}}
    {{- $requestValue := include "rvn-eks-cron.quantity" $request -}}
    {{- $limitValue := include "rvn-eks-cron.quantity" $limit -}}
    {{- if and $requestValue $limitValue (gt (float64 $requestValue) (float64 $limitValue)) -}}
      {{- fail (printf "resources.requests.%s (%v) is larger than resources.limits.%s (%v); Kubernetes requires a request to be at most its limit" $name $request $name $limit) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}
