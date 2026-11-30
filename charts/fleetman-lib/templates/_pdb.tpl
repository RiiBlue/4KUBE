{{/* PodDisruptionBudget : garde au moins 1 Pod pendant un drain (seulement si 2 réplicas ou plus). */}}
{{- define "fleetman-lib.pdb" -}}
{{- if gt (int .Values.replicaCount) 1 }}
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ .Release.Name }}
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
spec:
  minAvailable: 1
  selector:
    matchLabels:
      {{- include "fleetman-lib.selectorLabels" . | nindent 6 }}
{{- end }}
{{- end -}}
