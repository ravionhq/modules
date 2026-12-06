{{/*
Shared helpers for the rvn-aks-* Ravion application charts.

This file is intentionally duplicated (with the chart-name prefix rewritten)
across rvn-aks-web, rvn-aks-worker and rvn-aks-cron (ported from the
rvn-eks-* charts). The charts are fetched
individually by path from a clone of this repository, so each one must be
self-contained: a shared library chart would require `helm dependency update`
at deploy time, which the Ravion runner does not perform.
*/}}

{{/* Base name, truncated to the 63-char label limit. */}}
{{- define "rvn-aks-cron.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Fully qualified release name. */}}
{{- define "rvn-aks-cron.fullname" -}}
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

{{- define "rvn-aks-cron.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Selector labels. Immutable across upgrades — never add anything volatile. */}}
{{- define "rvn-aks-cron.selectorLabels" -}}
app.kubernetes.io/name: {{ include "rvn-aks-cron.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "rvn-aks-cron.labels" -}}
helm.sh/chart: {{ include "rvn-aks-cron.chart" . }}
{{ include "rvn-aks-cron.selectorLabels" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: ravion
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/*
Service account name. The federated identity credential on the workload's
managed identity names NAMESPACE + NAME as its subject, so this must be stable
and configurable.
*/}}
{{- define "rvn-aks-cron.serviceAccountName" -}}
{{- default (include "rvn-aks-cron.fullname" .) .Values.serviceAccount.name -}}
{{- end -}}

{{/* Name of the Kubernetes Secret materialized by the ExternalSecret. */}}
{{- define "rvn-aks-cron.secretName" -}}
{{- printf "%s-secrets" (include "rvn-aks-cron.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Container image reference. A digest, when supplied, wins over the tag. */}}
{{- define "rvn-aks-cron.image" -}}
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
{{- define "rvn-aks-cron.env" -}}
{{- range .Values.env }}
- name: {{ .name }}
  value: {{ .value | quote }}
{{- end }}
{{- range .Values.ravion.secrets }}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ include "rvn-aks-cron.secretName" $ }}
      key: {{ .name }}
{{- end }}
{{- end -}}

{{/*
Pod labels Workload Identity needs. The azure.workload.identity/use label opts
the pod into the AKS Workload Identity webhook, which projects a service
account token and sets AZURE_CLIENT_ID, AZURE_TENANT_ID and
AZURE_FEDERATED_TOKEN_FILE for Azure SDKs. Only rendered when
serviceAccount.azureClientId names a managed identity, so pods without one are
left alone.
*/}}
{{- define "rvn-aks-cron.workloadIdentityLabels" -}}
{{- if .Values.serviceAccount.azureClientId }}
azure.workload.identity/use: "true"
{{- end }}
{{- end -}}
