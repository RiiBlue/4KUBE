{{/* Volume persistant (PersistentVolumeClaim) des composants qui stockent des données. */}}
{{- define "fleetman-lib.pvc" -}}
{{- if .Values.persistence }}
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: {{ .Release.Name }}-data
  labels:
    {{- include "fleetman-lib.labels" . | nindent 4 }}
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: {{ .Values.persistence.size }}
{{- end }}
{{- end -}}
