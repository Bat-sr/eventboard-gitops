{{/* Name of every object: the service name (max 63 characters, the Kubernetes limit). */}}
{{- define "dotnet-service.fullname" -}}
{{- required "name is required" .Values.name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Labels used by selectors. They must never change after the first install. */}}
{{- define "dotnet-service.selectorLabels" -}}
app.kubernetes.io/name: {{ include "dotnet-service.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* Labels put on every object. */}}
{{- define "dotnet-service.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{ include "dotnet-service.selectorLabels" . }}
app.kubernetes.io/component: {{ .Values.component }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: eventboard
{{- end -}}

{{/*
Database env list (service container and migration Job).
ORDER MATTERS: Kubernetes only expands $(VAR) for variables defined EARLIER in the list,
so DB_USER, DB_PASSWORD and DB_NAME come before the connection string.
Passwords must be alphanumeric (the bootstrap script generates them that way),
because the password is placed into a ";"-separated connection string.
*/}}
{{- define "dotnet-service.dbEnv" -}}
- name: DB_USER
  valueFrom:
    secretKeyRef:
      name: {{ .Values.database.existingSecret }}
      key: username
- name: DB_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ .Values.database.existingSecret }}
      key: password
- name: DB_NAME
  valueFrom:
    secretKeyRef:
      name: {{ .Values.database.existingSecret }}
      key: database
- name: DB_HOST
  value: {{ .Values.database.host | quote }}
- name: DB_PORT
  value: {{ .Values.database.port | quote }}
- name: ConnectionStrings__DefaultConnection
  value: {{ printf "Host=%s;Port=%v;Database=$(DB_NAME);Username=$(DB_USER);Password=$(DB_PASSWORD)" .Values.database.host .Values.database.port | quote }}
{{- end -}}

{{/* All environment variables of the app container and the migration Job. */}}
{{- define "dotnet-service.env" -}}
- name: APP_VERSION
  value: {{ .Values.image.tag | quote }}
{{- if .Values.database.enabled }}
{{ include "dotnet-service.dbEnv" . }}
{{- end }}
{{- range .Values.secretEnv }}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ .secretName }}
      key: {{ .key }}
{{- end }}
{{- end -}}

{{/* Volume mounts for tmp, the key ring and secret files. */}}
{{- define "dotnet-service.volumeMounts" -}}
# The root filesystem is read-only, so ASP.NET gets a writable /tmp.
- name: tmp
  mountPath: /tmp
{{- if .Values.dataProtection.persistence.enabled }}
- name: keys
  mountPath: /app/keys
{{- end }}
{{- range .Values.secretFiles }}
- name: {{ .name }}
  mountPath: {{ .mountPath }}
  readOnly: true
{{- end }}
{{- end -}}

{{/* Secret volumes (without the tmp and keys volumes). */}}
{{- define "dotnet-service.secretVolumes" -}}
{{- range .Values.secretFiles }}
- name: {{ .name }}
  secret:
    secretName: {{ .secretName }}
    defaultMode: 288
    {{- if .items }}
    items:
      {{- range .items }}
      - key: {{ . }}
        path: {{ . }}
      {{- end }}
    {{- end }}
{{- end }}
{{- end -}}
