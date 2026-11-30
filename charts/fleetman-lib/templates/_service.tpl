{{/* Service interne (ClusterIP) des composants joints par un autre composant. */}}
{{- define "fleetman-lib.service" -}}
{{- if .Values.service }}
apiVersion: v1
kind: Service
metadata:
  name: {{ .Release.Name }}
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
spec:
  type: ClusterIP
  selector:
    {{- include "fleetman-lib.selectorLabels" . | nindent 4 }}
  ports:
    {{- toYaml .Values.service.ports | nindent 4 }}
{{- end }}
{{- end -}}
