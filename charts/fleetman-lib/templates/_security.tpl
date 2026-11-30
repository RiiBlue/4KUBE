{{/* Paramètres de sécurité communs (non-root, sans privilèges, lecture seule). */}}
{{- define "fleetman-lib.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: {{ .Values.security.runAsUser | default 10001 }}
runAsGroup: {{ .Values.security.runAsGroup | default 10001 }}
fsGroup: {{ .Values.security.fsGroup | default 10001 }}
fsGroupChangePolicy: OnRootMismatch
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{- define "fleetman-lib.containerSecurityContext" -}}
allowPrivilegeEscalation: false
privileged: false
readOnlyRootFilesystem: true
capabilities:
  drop:
    - ALL
{{- end -}}
