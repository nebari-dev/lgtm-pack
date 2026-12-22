{{/*
Expand the name of the chart.
*/}}
{{- define "nebari-lgtm-pack.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "nebari-lgtm-pack.fullname" -}}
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
Create chart name and version as used by the chart label.
*/}}
{{- define "nebari-lgtm-pack.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "nebari-lgtm-pack.labels" -}}
helm.sh/chart: {{ include "nebari-lgtm-pack.chart" . }}
{{ include "nebari-lgtm-pack.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "nebari-lgtm-pack.selectorLabels" -}}
app.kubernetes.io/name: {{ include "nebari-lgtm-pack.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
OIDC client secret name (created by nebari-operator).
Pattern: <fullname>-oidc-client
This helper hardcodes the chart name instead of using .Chart.Name so it
produces the correct name even when evaluated via tpl in subchart context
(where .Chart.Name would be the subchart's name, not the parent's).
*/}}
{{- define "nebari-lgtm-pack.oidc-secret-name" -}}
{{- $chartName := "nebari-lgtm-pack" -}}
{{- if contains $chartName .Release.Name -}}
{{- printf "%s-oidc-client" .Release.Name -}}
{{- else -}}
{{- printf "%s-%s-oidc-client" .Release.Name $chartName -}}
{{- end -}}
{{- end }}

{{/*
Keycloak OIDC base URL for constructing auth/token/userinfo endpoints.
Modern KeycloakX (v17+) uses "/" as the base path by default.
Set nebariapp.keycloakBasePath to "/auth" for legacy Keycloak installations.
*/}}
{{- define "nebari-lgtm-pack.keycloak-oidc-url" -}}
https://{{ .Values.nebariapp.keycloakHostname }}{{ .Values.nebariapp.keycloakBasePath }}/realms/{{ .Values.nebariapp.keycloakRealm | default "nebari" }}/protocol/openid-connect
{{- end }}

{{/*
Monolithic Mimir base configuration. mimir.extraConfig is deep-merged over
this in templates/mimir/configmap.yaml. Filesystem storage is valid here
because a single process owns the single /data volume — unlike distributed
mode, where a filesystem "bucket" is invisible to every other component
(issue #22).
*/}}
{{- define "nebari-lgtm-pack.mimir-monolithic-config" -}}
multitenancy_enabled: false

server:
  http_listen_port: 8080
  grpc_listen_port: 9095

# Classic architecture (no Kafka-backed ingest), matching the distributed
# mode's settings.
ingest_storage:
  enabled: false

# Single-process rings: every component talks to itself.
ingester:
  ring:
    instance_addr: 127.0.0.1
    kvstore:
      store: memberlist
    replication_factor: 1

distributor:
  ring:
    instance_addr: 127.0.0.1
    kvstore:
      store: memberlist

store_gateway:
  sharding_ring:
    replication_factor: 1

blocks_storage:
  backend: filesystem
  filesystem:
    dir: /data/blocks
  bucket_store:
    sync_dir: /data/tsdb-sync
  tsdb:
    dir: /data/tsdb

compactor:
  data_dir: /data/compactor
  sharding_ring:
    kvstore:
      store: memberlist

ruler_storage:
  backend: filesystem
  filesystem:
    dir: /data/rules

# The ruler is part of -target=all. Its working directory defaults to
# ./data-ruler/, which is unwritable for the non-root user on a read-only
# root filesystem — Mimir 3.0.1 hard-fails at startup without this.
ruler:
  rule_path: /data/ruler

# Default filepath (./metrics-activity.log) is not writable by the non-root
# container user; keep it on the data volume.
activity_tracker:
  filepath: /data/metrics-activity.log

limits:
  # Bound disk usage — unset means keep blocks forever (issue #22).
  compactor_blocks_retention_period: {{ .Values.mimir.retention }}
{{- end }}

{{/*
Mimir service host and port — switch between the chart's monolithic Service
and the mimir-distributed gateway based on which mode is enabled. Consumers
build URLs as http://<host>:<port>/... (Grafana datasource, OTel exporter).
*/}}
{{- define "nebari-lgtm-pack.mimir-host" -}}
{{- if index .Values "mimir-distributed" "enabled" -}}
{{- .Release.Name }}-mimir-gateway
{{- else -}}
{{- .Release.Name }}-mimir
{{- end -}}
{{- end }}

{{- define "nebari-lgtm-pack.mimir-port" -}}
{{- if index .Values "mimir-distributed" "enabled" -}}80{{- else -}}8080{{- end -}}
{{- end }}

{{/*
Truthy when any Mimir (monolithic or distributed) is part of this install;
empty string otherwise, so it can be used directly in `if` conditions.
*/}}
{{- define "nebari-lgtm-pack.mimir-enabled" -}}
{{- if or .Values.mimir.enabled (index .Values "mimir-distributed" "enabled") -}}true{{- end -}}
{{- end }}

{{/*
Truthy unless promtail.enabled is the bool false; empty string otherwise.
Helm's dependency condition treats a missing or non-bool value as enabled,
so the templates that read the switch must agree with it. A plain
`ne .Values.promtail.enabled false` fails to render on a string value.
*/}}
{{- define "nebari-lgtm-pack.promtail-enabled" -}}
{{- if not (and (kindIs "bool" .Values.promtail.enabled) (not .Values.promtail.enabled)) -}}true{{- end -}}
{{- end }}

{{/*
`helm upgrade --reuse-values` replaces this chart's defaults with the old
release's, which would silently bring back access to every Secret.
*/}}
{{- define "nebari-lgtm-pack.require-rbac-values" -}}
{{- if not (and .Values.rbac .Values.rbac.defaultsLoaded) }}
{{- fail "this chart's default rbac values are missing. If you are upgrading with --reuse-values, use --reset-then-reuse-values or pass your values file instead." }}
{{- end }}
{{- end }}

{{/*
Truthy when the audit Loki is on; empty string otherwise. A values file without
an audit key (as `helm upgrade --reuse-values` from 0.3.1 gives) is off.
*/}}
{{- define "nebari-lgtm-pack.audit.enabled" -}}
{{- if (.Values.audit | default dict).enabled -}}true{{- end -}}
{{- end }}

{{/*
The audit Loki's HTTP address inside the cluster. Read the name from the
subchart itself, so it follows lokiAudit.nameOverride and fullnameOverride.
Call only with the audit Loki on.
*/}}
{{- define "nebari-lgtm-pack.audit.lokiURL" -}}
{{- $loki := .Subcharts.lokiAudit -}}
http://{{ include "loki.fullname" $loki }}.{{ include "loki.namespace" $loki }}.svc.{{ $loki.Values.global.clusterDomain }}:{{ $loki.Values.loki.server.http_listen_port }}
{{- end }}

{{/*
Refuse an audit Loki that could lose events or share names with the shared
Loki. Call only with the audit Loki on.
*/}}
{{- define "nebari-lgtm-pack.audit.validate" -}}
{{- if not (hasKey .Subcharts "lokiAudit") }}
{{- fail (printf "audit.enabled must be the boolean true, got %s %q: Helm turns the audit Loki on only for a boolean, so nothing of it would render" (kindOf .Values.audit.enabled) (toString .Values.audit.enabled)) }}
{{- end }}
{{- $audit := .Subcharts.lokiAudit -}}
{{- if not $audit.Values.singleBinary.persistence.enabled }}
{{- fail "lokiAudit.singleBinary.persistence.enabled must be true: the audit Loki keeps events it has accepted on its volume until they reach storage, and nothing sends them again" }}
{{- end }}
{{- if $audit.Values.singleBinary.persistence.enableStatefulSetAutoDeletePVC }}
{{- fail "lokiAudit.singleBinary.persistence.enableStatefulSetAutoDeletePVC must be false: with it, turning audit off, uninstalling or scaling to 0 deletes the audit Loki's volume and every event on it" }}
{{- end }}
{{- if not $audit.Values.singleBinary.initContainers }}
{{- fail "lokiAudit.singleBinary.initContainers must not be empty: the audit Loki waits in an init container before it listens, so that its NetworkPolicy applies first" }}
{{- end }}
{{- /* The Loki chart renders the same single binary for both names: SingleBinary is the old name of Monolithic. */}}
{{- if not (has $audit.Values.deploymentMode (list "Monolithic" "SingleBinary")) }}
{{- fail (printf "lokiAudit.deploymentMode must be Monolithic (or its old name SingleBinary), got %q: the audit Loki's NetworkPolicy admits traffic only to single-binary pods" $audit.Values.deploymentMode) }}
{{- end }}
{{- if or $audit.Values.chunksCache.enabled $audit.Values.resultsCache.enabled }}
{{- fail "lokiAudit.chunksCache.enabled and lokiAudit.resultsCache.enabled must be false: the audit Loki's NetworkPolicy admits traffic only to single-binary pods, and its caches would be other pods" }}
{{- end }}
{{- $shared := .Subcharts.loki -}}
{{- $auditName := include "loki.fullname" $audit -}}
{{- if or (eq $auditName (include "loki.fullname" $shared)) (eq (include "loki.name" $audit) (include "loki.name" $shared)) }}
{{- fail (printf "the audit Loki and the shared Loki would both be named %q: choose a release name that does not contain %q, or set lokiAudit.fullnameOverride" $auditName (include "loki.name" $audit)) }}
{{- end }}
{{- include "nebari-lgtm-pack.audit.validateSources" . }}
{{- end }}

{{/*
Refuse an audit.sources list the collector cannot serve safely: app is a
constant of the port, so two sources on one port, or one name twice, would
let one application write under another's name. Call only with audit on.
*/}}
{{- define "nebari-lgtm-pack.audit.validateSources" -}}
{{- $dnsLabel := "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" -}}
{{- $reserved := list "8888" "13133" -}}
{{- $apps := dict -}}
{{- $ports := dict -}}
{{- if not (kindIs "slice" (.Values.audit.sources | default list)) }}
{{- fail (printf "audit.sources must be a list of {namespace, app, format, port}, got %s" (kindOf .Values.audit.sources)) }}
{{- end }}
{{- range $s := (.Values.audit.sources | default list) }}
{{- $app := toString $s.app }}
{{- if not (regexMatch $dnsLabel $app) }}
{{- fail (printf "audit.sources: app %q is not a DNS label (lowercase letters, digits and '-', at most 63): it names the source's receiver, pipelines and stream" $app) }}
{{- end }}
{{- if hasKey $apps $app }}
{{- fail (printf "audit.sources: app %q is listed twice: each application needs one entry, with one port" $app) }}
{{- end }}
{{- $_ := set $apps $app true }}
{{- if not (regexMatch $dnsLabel (toString $s.namespace)) }}
{{- fail (printf "audit.sources: namespace %q of app %q is not a DNS label" (toString $s.namespace) $app) }}
{{- end }}
{{- if ne (toString $s.format) "v1" }}
{{- fail (printf "audit.sources: format %q of app %q is not supported yet: this version of the chart takes only format v1, events sent over OTLP" (toString $s.format) $app) }}
{{- end }}
{{- $port := toString $s.port }}
{{- if or (not (or (kindIs "int64" $s.port) (kindIs "float64" $s.port) (kindIs "int" $s.port))) (not (regexMatch "^[0-9]+$" $port)) (lt (atoi $port) 1024) (gt (atoi $port) 65535) (has $port $reserved) }}
{{- fail (printf "audit.sources: port %s of app %q must be a whole number from 1024 to 65535, other than the collector's own 8888 (metrics) and 13133 (health)" $port $app) }}
{{- end }}
{{- if hasKey $ports $port }}
{{- fail (printf "audit.sources: port %s is used by both %q and %q: app is a constant of the port, so each source needs its own" $port (get $ports $port) $app) }}
{{- end }}
{{- $_ := set $ports $port $app }}
{{- end }}
{{- if and .Values.audit.sources (not .Values.audit.collector) }}
{{- fail "audit.collector has no values, as after `helm upgrade --reuse-values` from a release without it: the audit collector would have no image and would not wait before it listens. Use --reset-then-reuse-values or pass your values file instead." }}
{{- end }}
{{- if and .Values.audit.sources .Values.audit.collector (not .Values.audit.collector.initContainers) }}
{{- fail "audit.collector.initContainers must not be empty: the audit collector waits in an init container before it listens, so that its NetworkPolicy applies first" }}
{{- end }}
{{- if and .Values.audit.sources .Values.audit.collector (not .Values.audit.collector.metricsScraper) }}
{{- fail "audit.collector.metricsScraper must not be empty: it names who may scrape the collector's metrics port (8888), and the NetworkPolicy needs a peer for it" }}
{{- end }}
{{- end }}

{{/*
Refuse an audit route that would render without its check, or with a value
that cannot work: Envoy Gateway checks no issuer when issuer is empty and no
audience when audiences is empty, an Allow rule needs a group, a zero timeout
means none (Gateway API), and signing keys fetched over plain http can be
replaced by anyone on the path. Call only with audit on and a route asked
for (hostname or issuer set).
*/}}
{{- define "nebari-lgtm-pack.audit.validateRoute" -}}
{{- $route := .Values.audit.route -}}
{{- if not (toString ($route.hostname | default "")) }}
{{- fail "audit.route.hostname must not be empty: the audit route answers only on its own hostname. To render no route, leave out both audit.route.hostname and audit.route.issuer" }}
{{- end }}
{{- if not (and (kindIs "string" $route.hostname) (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" $route.hostname)) }}
{{- fail (printf "audit.route.hostname must be one lowercase DNS name, with no scheme, port, path or wildcard, got %q: the audit route answers only on its own hostname" (toString $route.hostname)) }}
{{- end }}
{{- if not (toString ($route.issuer | default "")) }}
{{- fail "audit.route.issuer must not be empty: without it Envoy Gateway accepts a token from any issuer" }}
{{- end }}
{{- $schemes := ternary "^(https|http)://[^ ]+$" "^https://[^ ]+$" (eq (toString $route.allowInsecureIssuer) "true") -}}
{{- if not (and (kindIs "string" $route.issuer) (regexMatch $schemes $route.issuer)) }}
{{- fail (printf "audit.route.issuer must be an https URL, got %q: Envoy fetches the signing keys from it (unless audit.route.jwksURI is set), and over http anyone on the path could replace them. Only for an issuer reached over a network you trust, such as an in-cluster test Keycloak, set audit.route.allowInsecureIssuer: true" (toString $route.issuer)) }}
{{- end }}
{{- if hasSuffix "/" $route.issuer }}
{{- fail (printf "audit.route.issuer must not end with \"/\", got %q: it must be the token's iss exactly as Keycloak writes it (no trailing slash), or every token is refused with a 401" $route.issuer) }}
{{- end }}
{{- $jwks := include "nebari-lgtm-pack.audit.route.jwksURI" . -}}
{{- if not (regexMatch $schemes $jwks) }}
{{- fail (printf "audit.route.jwksURI must be an https URL, got %q: anyone who can answer it can supply signing keys and so any token. Only for keys fetched over a network you trust set audit.route.allowInsecureIssuer: true" $jwks) }}
{{- end }}
{{- if not (toString ($route.audience | default "")) }}
{{- fail "audit.route.audience must not be empty: without it Envoy Gateway accepts a token for any audience. It must be the audience Tapas asks for" }}
{{- end }}
{{- if not (kindIs "string" $route.audience) }}
{{- fail (printf "audit.route.audience must be one audience name, got %s: it must be the audience Tapas asks for" (kindOf $route.audience)) }}
{{- end }}
{{- $groupsOK := and (kindIs "slice" $route.groups) (gt (len (default list $route.groups)) 0) -}}
{{- if $groupsOK }}
{{- range $route.groups }}
{{- if not (and (kindIs "string" .) (trim (toString .))) }}{{- $groupsOK = false }}{{- end }}
{{- end }}
{{- end }}
{{- if not $groupsOK }}
{{- fail "audit.route.groups must be a list of one or more group names: the route allows only a token whose groups claim holds one of them" }}
{{- end }}
{{- $timeout := toString ($route.timeout | default "") -}}
{{- if not (and (regexMatch "^([0-9]{1,5}(h|m|s|ms)){1,4}$" $timeout) (regexMatch "[1-9]" $timeout)) }}
{{- fail (printf "audit.route.timeout must be a Gateway API duration above zero such as 30s, got %q: without it, or with zero, which Gateway API reads as no timeout, a slow query ends as a reset instead of a 504" $timeout) }}
{{- end }}
{{- if not $route.parentRef }}
{{- fail "audit.route.parentRef must name the Gateway listener the audit route attaches to" }}
{{- end }}
{{- end }}

{{/*
Where Envoy fetches the issuer's signing keys: audit.route.jwksURI, or
Keycloak's address under the issuer.
*/}}
{{- define "nebari-lgtm-pack.audit.route.jwksURI" -}}
{{- $route := .Values.audit.route -}}
{{- $route.jwksURI | default (printf "%s/protocol/openid-connect/certs" (trimSuffix "/" (toString $route.issuer))) -}}
{{- end }}

{{/*
The collector's labels. The audit Loki's NetworkPolicy admits pods with
app.kubernetes.io/name audit-collector and this release's instance
(audit.lokiAccess.collector).
*/}}
{{- define "nebari-lgtm-pack.audit.collector.selectorLabels" -}}
app.kubernetes.io/name: audit-collector
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "nebari-lgtm-pack.audit.collector.labels" -}}
helm.sh/chart: {{ include "nebari-lgtm-pack.chart" . }}
{{ include "nebari-lgtm-pack.audit.collector.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "nebari-lgtm-pack.audit.collector.fullname" -}}
{{- printf "%s-audit-collector" .Release.Name | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
The OTLP attributes of audit event format v1, in the format's field order
(time is the record's timestamp). Anything else a source sends is dropped.
*/}}
{{- define "nebari-lgtm-pack.audit.v1.attributes" -}}
- audit.audit_version
- audit.id
- audit.action
- audit.result
- audit.outcome
- audit.operation
- audit.count
- audit.bytes
- audit.actor.kind
- audit.actor.component
- audit.actor.subject
- audit.via.kind
- audit.via.token_id
- audit.object.kind
- audit.object.id
- audit.object.owner_subject
- audit.source_ip
{{- end }}

{{/*
The optional text fields of format v1. An empty one counts as absent.
*/}}
{{- define "nebari-lgtm-pack.audit.v1.optionalText" -}}
- audit.outcome
- audit.operation
- audit.actor.component
- audit.actor.subject
- audit.via.token_id
- audit.object.id
- audit.object.owner_subject
- audit.source_ip
{{- end }}

{{/*
The rules of audit event format v1, by the format's rule names and in the
format's order: an event that breaks several is recorded under the first.
Written once and used by every v1 source. A condition is true when the event
breaks the rule; a value of the wrong type breaks its field's rule.
*/}}
{{- define "nebari-lgtm-pack.audit.v1.rules" -}}
- rule: audit_version.value
  condition: 'not IsInt(log.attributes["audit.audit_version"]) or log.attributes["audit.audit_version"] != 1'
- rule: id.pattern
  condition: 'log.attributes["audit.id"] == nil or not IsString(log.attributes["audit.id"]) or not IsMatch(log.attributes["audit.id"], "^[A-Za-z0-9._:/-]{1,128}$")'
- rule: time.required
  condition: 'log.time_unix_nano == 0'
- rule: action.pattern
  condition: 'log.attributes["audit.action"] == nil or not IsString(log.attributes["audit.action"]) or not IsMatch(log.attributes["audit.action"], "^[a-z0-9_.]{1,64}$")'
- rule: result.value
  condition: 'log.attributes["audit.result"] == nil or not IsString(log.attributes["audit.result"]) or not IsMatch(log.attributes["audit.result"], "^(allowed|refused)$")'
- rule: outcome.pattern
  condition: 'log.attributes["audit.outcome"] != nil and (not IsString(log.attributes["audit.outcome"]) or not IsMatch(log.attributes["audit.outcome"], "^[a-z0-9_.]{1,64}$"))'
- rule: operation.pattern
  condition: 'log.attributes["audit.operation"] != nil and (not IsString(log.attributes["audit.operation"]) or not IsMatch(log.attributes["audit.operation"], "^[A-Za-z0-9_.-]{1,128}$"))'
- rule: count.range
  condition: 'log.attributes["audit.count"] != nil and (not IsInt(log.attributes["audit.count"]) or log.attributes["audit.count"] < 0)'
- rule: bytes.range
  condition: 'log.attributes["audit.bytes"] != nil and (not IsInt(log.attributes["audit.bytes"]) or log.attributes["audit.bytes"] < 0)'
- rule: actor.kind.value
  condition: 'log.attributes["audit.actor.kind"] == nil or not IsString(log.attributes["audit.actor.kind"]) or not IsMatch(log.attributes["audit.actor.kind"], "^(person|system|app)$")'
- rule: actor.component.system_only
  condition: 'log.attributes["audit.actor.component"] != nil and log.attributes["audit.actor.kind"] != "system"'
- rule: actor.component.pattern
  condition: 'log.attributes["audit.actor.component"] != nil and (not IsString(log.attributes["audit.actor.component"]) or not IsMatch(log.attributes["audit.actor.component"], "^[a-z0-9_.]{1,64}$"))'
- rule: actor.subject.pattern
  condition: 'log.attributes["audit.actor.subject"] != nil and (not IsString(log.attributes["audit.actor.subject"]) or not IsMatch(log.attributes["audit.actor.subject"], "^[A-Za-z0-9._:/-]{1,128}$"))'
- rule: via.kind.value
  condition: 'log.attributes["audit.via.kind"] == nil or not IsString(log.attributes["audit.via.kind"]) or not IsMatch(log.attributes["audit.via.kind"], "^(session|token|system|trusted)$")'
- rule: via.token_id.pattern
  condition: 'log.attributes["audit.via.token_id"] != nil and (not IsString(log.attributes["audit.via.token_id"]) or not IsMatch(log.attributes["audit.via.token_id"], "^[A-Za-z0-9._:/-]{1,128}$"))'
- rule: object.kind.pattern
  condition: 'log.attributes["audit.object.kind"] == nil or not IsString(log.attributes["audit.object.kind"]) or not IsMatch(log.attributes["audit.object.kind"], "^[a-z0-9_.]{1,64}$")'
- rule: object.id.pattern
  condition: 'log.attributes["audit.object.id"] != nil and (not IsString(log.attributes["audit.object.id"]) or not IsMatch(log.attributes["audit.object.id"], "^[A-Za-z0-9._:/-]{1,128}$"))'
- rule: object.owner_subject.pattern
  condition: 'log.attributes["audit.object.owner_subject"] != nil and (not IsString(log.attributes["audit.object.owner_subject"]) or not IsMatch(log.attributes["audit.object.owner_subject"], "^[A-Za-z0-9._:/-]{1,128}$"))'
- rule: source_ip.address
  condition: 'log.attributes["audit.source_ip"] != nil and (not IsString(log.attributes["audit.source_ip"]) or not IsInCIDR(log.attributes["audit.source_ip"], ["0.0.0.0/0", "::/0"]))'
{{- end }}

{{/*
The audit collector's config. Per v1 source <app>: the receiver otlp/<app> on
its port feeds logs/<app>, whose transform keeps only the format's attributes
and sets app to the constant <app>; routing/<app> sends an event that breaks a
rule to logs/<app>.<rule>, whose debug exporter logs and counts it with no
field value, and the rest to logs/<app>.store, which writes the body and sends
it to the audit Loki. Nothing batches, queues or retries, so a sender gets the
audit Loki's own answer. The collector's own log is not sampled: by default
it keeps the first 10 lines with one message in 10 s, and every reject is a
line with the same message, so most would go unlogged. Call only with audit
on and a source listed. Its own metrics carry service.name
nebari-audit-collector, which Mimir stores as their job label: the audit
dashboard and alerts tell its series from any other collector's by it.
*/}}
{{- define "nebari-lgtm-pack.audit.collector.config" -}}
{{- $attributes := include "nebari-lgtm-pack.audit.v1.attributes" . | fromYamlArray -}}
{{- $rules := include "nebari-lgtm-pack.audit.v1.rules" . | fromYamlArray -}}
{{- $keep := list -}}
{{- $hashed := list "resource.attributes[\"app\"]" "log.time_unix_nano" -}}
{{- range $attributes }}
{{- $keep = append $keep (printf "%q" .) -}}
{{- $hashed = append $hashed (printf "log.attributes[%q]" .) -}}
{{- end -}}
{{- /*
One value per attribute. OTLP lets a sender give an attribute twice, and the
collector keeps both, but reads only the first: a rule would check one value
while the audit Loki stored the other, outside the body's hash. Each
attribute is taken out once; if it is still there, the two values become a
list, which breaks the field's own rule, as a list does. The attributes are
then written back from these single values, and only those the event has:
without the where, set writes an attribute with no value for each field the
event left out. An optional text field that is
empty counts as absent, as the format says, so it is removed before the rules
and the body's hash, which then match those of the event without it.
*/ -}}
{{- $single := list -}}
{{- range $attributes }}
{{- $single = append $single (printf "set(log.cache[%q], log.attributes[%q]) where log.attributes[%q] != nil" . . .) -}}
{{- $single = append $single (printf "delete_key(log.attributes, %q)" .) -}}
{{- $single = append $single (printf "set(log.cache[%q], [log.cache[%q], log.attributes[%q]]) where log.attributes[%q] != nil" . . . .) -}}
{{- end -}}
{{- $single = append $single "keep_keys(log.attributes, [])" -}}
{{- range $attributes }}
{{- $single = append $single (printf "set(log.attributes[%q], log.cache[%q]) where log.cache[%q] != nil" . . .) -}}
{{- end -}}
{{- range (include "nebari-lgtm-pack.audit.v1.optionalText" . | fromYamlArray) }}
{{- $single = append $single (printf "delete_key(log.attributes, %q) where log.attributes[%q] == \"\"" . .) -}}
{{- end -}}
{{- $receivers := dict -}}
{{- $processors := dict -}}
{{- $connectors := dict -}}
{{- $exporters := dict -}}
{{- $pipelines := dict -}}
{{- $noQueue := dict "enabled" false -}}
{{- $_ := set $processors "transform/body" (dict
  "error_mode" "propagate"
  "log_statements" (list (dict "context" "log" "statements" (list
    (printf "set(log.body, Concat([log.attributes[\"audit.id\"], SHA256(Concat([%s], \"|\"))], \" \"))" (join ", " $hashed))
  )))
) -}}
{{- $_ := set $exporters "otlp_http/audit-loki" (dict
  "logs_endpoint" (printf "%s/otlp/v1/logs" (include "nebari-lgtm-pack.audit.lokiURL" .))
  "compression" "none"
  "timeout" "10s"
  "sending_queue" $noQueue
  "retry_on_failure" (dict "enabled" false)
) -}}
{{- range $s := .Values.audit.sources }}
{{- $app := $s.app }}
{{- $_ := set $receivers (printf "otlp/%s" $app) (dict "protocols" (dict "http" (dict "endpoint" (printf "0.0.0.0:%d" (int $s.port))))) -}}
{{- $_ := set $processors (printf "transform/%s" $app) (dict
  "error_mode" "propagate"
  "log_statements" (list
    (dict "context" "log" "statements" (concat
      (list (printf "keep_keys(log.attributes, [%s])" (join ", " $keep)))
      $single
      (list
      "set(log.trace_id, TraceID(0x00000000000000000000000000000000))"
      "set(log.span_id, SpanID(0x0000000000000000))"
      "set(log.flags, 0)"
      "set(log.observed_time_unix_nano, 0)"
      "set(log.severity_text, \"\")"
      "set(log.severity_number, 0)"
      "set(log.dropped_attributes_count, 0)"
    )))
    (dict "context" "resource" "statements" (list
      "keep_keys(resource.attributes, [])"
      (printf "set(resource.attributes[\"app\"], %q)" $app)
    ))
    (dict "context" "scope" "statements" (list
      "set(scope.name, \"\")"
      "set(scope.version, \"\")"
      "keep_keys(scope.attributes, [])"
      "set(scope.dropped_attributes_count, 0)"
    ))
  )
) -}}
{{- $table := list -}}
{{- range $rules }}
{{- $rejects := printf "logs/%s.%s" $app .rule -}}
{{- $table = append $table (dict "context" "log" "condition" .condition "pipelines" (list $rejects)) -}}
{{- $_ := set $exporters (printf "debug/%s.%s" $app .rule) (dict "verbosity" "basic" "sampling_initial" 1000000 "sending_queue" $noQueue) -}}
{{- $_ := set $pipelines $rejects (dict "receivers" (list (printf "routing/%s" $app)) "exporters" (list (printf "debug/%s.%s" $app .rule))) -}}
{{- end }}
{{- $_ := set $connectors (printf "routing/%s" $app) (dict
  "error_mode" "propagate"
  "default_pipelines" (list (printf "logs/%s.store" $app))
  "table" $table
) -}}
{{- $_ := set $pipelines (printf "logs/%s" $app) (dict
  "receivers" (list (printf "otlp/%s" $app))
  "processors" (list (printf "transform/%s" $app))
  "exporters" (list (printf "routing/%s" $app))
) -}}
{{- $_ := set $pipelines (printf "logs/%s.store" $app) (dict
  "receivers" (list (printf "routing/%s" $app))
  "processors" (list "transform/body")
  "exporters" (list "otlp_http/audit-loki")
) -}}
{{- end }}
{{- $config := dict
  "receivers" $receivers
  "processors" $processors
  "connectors" $connectors
  "exporters" $exporters
  "extensions" (dict "health_check" (dict "endpoint" "0.0.0.0:13133"))
  "service" (dict
    "extensions" (list "health_check")
    "pipelines" $pipelines
    "telemetry" (dict
      "resource" (dict "service.name" "nebari-audit-collector")
      "logs" (dict "encoding" "json" "sampling" (dict "enabled" false))
      "metrics" (dict "level" "detailed" "readers" (list (dict "pull" (dict "exporter" (dict "prometheus" (dict "host" "0.0.0.0" "port" 8888))))))
    )
  )
-}}
{{- toYaml $config }}
{{- end }}

{{/*
The audit collector's NetworkPolicy rule for one source: its namespace, to its
port. Called with the source's entry.
*/}}
{{- define "nebari-lgtm-pack.audit.collector.sourceRule" -}}
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: {{ .namespace }}
  ports:
    - port: {{ int .port }}
      protocol: TCP
{{- end }}
