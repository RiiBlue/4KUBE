{{/*
=====================================================================
 fleetman-lib : fonctions utilitaires (noms, labels, image)
 Le "_" au début du nom de fichier = Helm ne génère aucun objet ici.
=====================================================================
*/}}

{{/* Nom court du composant : nom du chart (ex. fleetman-queue) */}}
{{- define "fleetman-lib.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Nom complet des objets = nom de la release.
Argo CD nomme la release comme le dossier du chart (fleetman-queue...),
donc le Service s'appelle exactement "fleetman-queue" : c'est le nom DNS
attendu par les autres composants.
*/}}
{{- define "fleetman-lib.fullname" -}}
{{- default .Release.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Labels de sélection : NE JAMAIS les modifier après le 1er déploiement (selector immuable) */}}
{{- define "fleetman-lib.selectorLabels" -}}
app.kubernetes.io/name: {{ include "fleetman-lib.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* Labels standard app.kubernetes.io/* posés sur tous les objets */}}
{{- define "fleetman-lib.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{ include "fleetman-lib.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/component: {{ .Values.component | default "application" }}
app.kubernetes.io/part-of: fleetman
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* Image "repository:tag" : tag obligatoire, "latest" interdit */}}
{{- define "fleetman-lib.image" -}}
{{- $repo := required "image.repository est obligatoire" .Values.image.repository -}}
{{- $tag := required "image.tag est obligatoire (tag figé)" .Values.image.tag | toString -}}
{{- if eq $tag "latest" -}}
{{- fail "image.tag=latest est interdit : utilisez un tag figé" -}}
{{- end -}}
{{- printf "%s:%s" $repo $tag -}}
{{- end -}}
