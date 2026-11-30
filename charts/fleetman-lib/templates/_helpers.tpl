{{/* Fonctions communes : noms, labels et image des composants. */}}
{{- define "fleetman-lib.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "fleetman-lib.fullname" -}}
{{- default .Release.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "fleetman-lib.selectorLabels" -}}
app.kubernetes.io/name: {{ include "fleetman-lib.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "fleetman-lib.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{ include "fleetman-lib.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/component: {{ .Values.component | default "application" }}
app.kubernetes.io/part-of: fleetman
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "fleetman-lib.image" -}}
{{- $repo := required "image.repository est obligatoire" .Values.image.repository -}}
{{- $tag := required "image.tag est obligatoire (tag figé)" .Values.image.tag | toString -}}
{{- if eq $tag "latest" -}}
{{- fail "image.tag=latest est interdit : utilisez un tag figé" -}}
{{- end -}}
{{- printf "%s:%s" $repo $tag -}}
{{- end -}}
