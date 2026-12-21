{{/*
Chart name, overridable with nameOverride.
Truncated to 63 chars, the limit for Kubernetes names and label values.
*/}}
{{- define "nri-cpuset-partition.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Fully qualified app name, overridable with fullnameOverride.
The release name is used as is when it already contains the chart name.
*/}}
{{- define "nri-cpuset-partition.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Selector labels; immutable on the DaemonSet once created.
*/}}
{{- define "nri-cpuset-partition.selectorLabels" -}}
app.kubernetes.io/name: {{ include "nri-cpuset-partition.name" . }}
{{- end }}

{{/*
Common labels: the selector labels plus release and version metadata.
Not used in the selector, so they can change between upgrades.
*/}}
{{- define "nri-cpuset-partition.labels" -}}
{{ include "nri-cpuset-partition.selectorLabels" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name (.Chart.Version | replace "+" "_") | trunc 63 | trimSuffix "-" }}
{{- end }}