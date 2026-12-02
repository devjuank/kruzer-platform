{{/*
Shared pieces for every component Application (plan §4, §7).
*/}}

{{/* Fail early if the infra contract values were not injected. */}}
{{- define "apps.domain" -}}
{{- required "cluster.domain is required (injected by bootstrap from the infra contract)" .Values.cluster.domain -}}
{{- end -}}

{{/*
Values files of a component: common first, then the environment override.
Usage: include "apps.valueFiles" (dict "root" $ "dir" "argocd")
*/}}
{{- define "apps.valueFiles" -}}
valueFiles:
  - $values/platform/{{ .dir }}/values.yaml
  - $values/clusters/{{ .root.Values.env }}/overrides/{{ .dir }}.yaml
ignoreMissingValueFiles: true
{{- end -}}

{{/* This repo's URL, derived from github.owner + repo.name (same rule as scripts/lib.sh). */}}
{{- define "apps.repoURL" -}}
git@github.com:{{ required "github.owner is required" .Values.github.owner }}/{{ required "repo.name is required" .Values.repo.name }}.git
{{- end -}}

{{/* Second source: this repo, referenced as $values by the chart source. */}}
{{- define "apps.valuesSource" -}}
- repoURL: {{ include "apps.repoURL" . }}
  targetRevision: {{ .Values.repo.revision }}
  ref: values
{{- end -}}

{{/* Same cluster, same sync policy for every component.
Usage: include "apps.common" (dict "namespace" "x" ["nsLabels" (dict "k" "v")]) */}}
{{- define "apps.common" -}}
destination:
  server: https://kubernetes.default.svc
  namespace: {{ .namespace }}
syncPolicy:
  automated:
    prune: true     # delete what was removed from Git
    selfHeal: true  # revert manual changes in the cluster
  syncOptions:
    - CreateNamespace=true
    - ServerSideApply=true
    - RespectIgnoreDifferences=true   # fields in ignoreDifferences are not overwritten on sync
  {{- with .nsLabels }}
  # Labels of the namespace Argo CD creates (for example, kruzer.io/registry-pull).
  managedNamespaceMetadata:
    labels:
      {{- toYaml . | nindent 6 }}
  {{- end }}
  retry:
    limit: 10
    backoff:
      duration: 10s
      factor: 2
      maxDuration: 3m
{{- end -}}
