#!/usr/bin/env bash
# Template-rendering assertions for both Mimir modes (monolithic default,
# distributed opt-in). Uses `helm template` and `yq`, no cluster required.
# Prerequisites: helm dependency update chart; mikefarah yq 4.53.2 or later and jq on PATH
set -euo pipefail

command -v yq >/dev/null || { echo "yq (mikefarah 4.53.2 or later) is required: https://github.com/mikefarah/yq" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required: https://jqlang.org" >&2; exit 1; }

CHART="$(cd "$(dirname "$0")/.." && pwd)"

fail() { echo "ASSERT FAIL: $1" >&2; exit 1; }

# assert_contains <var-name> <pattern> <message>
assert_contains() {
  if ! grep -q -- "$2" <<<"${!1}"; then fail "$3"; fi
}

# assert_not_contains <var-name> <pattern> <message>
assert_not_contains() {
  if grep -q -- "$2" <<<"${!1}"; then fail "$3"; fi
}

# --- Each dependency comes from the repository that maintains it ---
# Grafana Labs moved its open-source charts to grafana-community. The grafana and
# tempo charts left in grafana/helm-charts are deprecated, and grafana/loki from
# 7.1 is the Grafana Enterprise Logs chart. Loki is listed twice: the shared
# Loki and the audit Loki (alias lokiAudit).
expected_repos="grafana=https://grafana-community.github.io/helm-charts
kube-state-metrics=https://prometheus-community.github.io/helm-charts
loki=https://grafana-community.github.io/helm-charts
loki=https://grafana-community.github.io/helm-charts
mimir-distributed=https://grafana.github.io/helm-charts
prometheus-node-exporter=https://prometheus-community.github.io/helm-charts
promtail=https://grafana.github.io/helm-charts
tempo=https://grafana-community.github.io/helm-charts"
for file in Chart.yaml Chart.lock; do
  repos="$(yq -N '.dependencies[] | .name + "=" + .repository' "$CHART/$file" | sort)"
  [ "$repos" = "$expected_repos" ] || fail "${file}: each dependency must come from the repository that maintains it, got: ${repos//$'\n'/, }"
done
# subchart_tgz <chart>: the one archive helm dependency update fetched for it.
subchart_tgz() {
  local found=("$CHART"/charts/"$1"-[0-9]*.tgz)
  [ -e "${found[0]}" ] || fail "no archive for subchart $1 in charts/: run helm dependency update"
  [ "${#found[@]}" -eq 1 ] || fail "more than one archive for subchart $1 in charts/: ${found[*]##*/}"
  echo "${found[0]}"
}
# What helm dependency update fetched: no deprecated chart, and Loki's open-source chart.
# Promtail is deprecated with no successor chart; lgtm-pack#35 removes it.
for tgz in "$CHART"/charts/*.tgz; do
  # The archive's top directory is the chart's name, whatever its version looks like.
  name="$(tar tzf "$tgz" | awk -F/ 'NR == 1 { print $1 }')"
  meta="$(tar xzOf "$tgz" "${name}/Chart.yaml")"
  if [ "$name" != promtail ] && [ "$(yq '.deprecated // false' <<<"$meta")" != "false" ]; then
    fail "${name}: the fetched chart is deprecated"
  fi
  # The Grafana Enterprise Logs chart has an `enterprise` block; the open-source chart removed it.
  if [ "$name" = loki ] && [ "$(tar xzOf "$tgz" loki/values.yaml | yq 'has("enterprise")')" != "false" ]; then
    fail "loki: the fetched chart is the Grafana Enterprise Logs chart"
  fi
done

# docs_from <var-name> <regex on the Source path>: the documents rendered from
# there, one JSON line each. docs_except: all the others.
docs_select() {
  awk -v re="$2" -v want="$3" '
    function flush() { if (buf != "" && keep == want) printf "%s", buf }
    /^---$/ { flush(); buf = "---\n"; keep = 0; next }
    { buf = buf $0 "\n" }
    /^# Source: / { if ($3 ~ re) keep = 1 }
    END { flush() }' <<<"${!1}" | yq -o json -I0 'select(.kind != null)'
}
docs_from() { docs_select "$1" "$2" 1; }
docs_except() { docs_select "$1" "$2" 0; }
# Where the audit Loki's own objects come from (not its chart's subcharts).
AUDIT_SOURCES='^nebari-lgtm-pack/(charts/lokiAudit/templates/|templates/audit/)'

echo "== rendering default (monolithic) mode =="
DEFAULT_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false)"

echo "== rendering distributed mode =="
DIST_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false \
  --set mimir-distributed.enabled=true)"

echo "== rendering with the audit Loki on =="
AUDIT_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false \
  --set audit.enabled=true)"

# --- Mode toggle: exactly one Mimir topology renders per mode ---
assert_not_contains DEFAULT_OUT 'name: test-mimir-ingester' \
  "default mode must not render mimir-distributed components"
assert_contains DIST_OUT 'name: test-mimir-ingester' \
  "distributed mode must render mimir-distributed components"
assert_contains DIST_OUT 'name: test-mimir-gateway' \
  "distributed mode must render the mimir gateway"

# --- Monolithic Mimir (default) ---
assert_contains DEFAULT_OUT 'serviceName: test-mimir$' \
  "default mode must render the monolithic Mimir StatefulSet"
assert_contains DEFAULT_OUT 'name: test-mimir-config' \
  "default mode must render the monolithic Mimir ConfigMap"
assert_contains DEFAULT_OUT 'compactor_blocks_retention_period: 30d' \
  "monolithic config must bound retention (issue #22)"
assert_contains DEFAULT_OUT 'checksum/config' \
  "monolithic StatefulSet must roll on config changes"
assert_contains DEFAULT_OUT 'rule_path: /data/ruler' \
  "monolithic ruler workdir must be on the data volume (startup crash otherwise)"
assert_not_contains DIST_OUT 'serviceName: test-mimir$' \
  "distributed mode must not render the monolithic StatefulSet"

# --- Grafana image: not the subchart's default distroless build ---
# The admin password hook runs /bin/sh, and the distroless image has no shell.
assert_contains DEFAULT_OUT 'image: "\?docker.io/grafana/grafana:[0-9]' \
  "Grafana must render a versioned image"
assert_not_contains DEFAULT_OUT 'image: "\?docker.io/grafana/grafana:.*distroless' \
  "Grafana must not run the distroless image: the admin password hook needs a shell"
# A tag ahead of the subchart's appVersion (a security fix) is fine; one behind it is not.
grafana_tag="$(yq -N 'select(.kind == "Deployment" and .metadata.name == "test-grafana") | .spec.template.spec.containers[] | select(.name == "grafana") | .image | sub(".*:", "")' <<<"$DEFAULT_OUT")"
grafana_app="$(tar xzOf "$(subchart_tgz grafana)" grafana/Chart.yaml | yq '.appVersion')"
[ "$(printf '%s\n%s\n' "$grafana_app" "$grafana_tag" | sort -V | head -n 1)" = "$grafana_app" ] \
  || fail "Grafana's image ${grafana_tag} must not be older than the grafana subchart's appVersion ${grafana_app}"

# --- Loki: a single-member ring gains nothing from aborting a failed memberlist join ---
# The subchart aborts after ten failed joins, about four minutes, and its memberlist
# Service lists only Ready pods, so a slow start would crash-loop the shared Loki.
abort="$(yq -N 'select(.kind == "ConfigMap" and .metadata.name == "loki") | .data."config.yaml"' <<<"$DEFAULT_OUT" | yq '.memberlist.abort_if_cluster_join_fails')"
[ "$abort" = "false" ] || fail "the shared Loki must not abort when it cannot join memberlist, got [${abort}]"

# --- Services this chart's datasources, collector override and Promtail point at ---
# service_ports <var-name> <service-name>: its ports, sorted, on one line.
service_ports() {
  yq -N "select(.kind == \"Service\" and .metadata.name == \"$2\") | .spec.ports[].port" <<<"${!1}" | sort -n | xargs
}
for want in "test-grafana:80" "test-loki:3100" "test-tempo:3200" "test-tempo:4317"; do
  ports=" $(service_ports DEFAULT_OUT "${want%%:*}") "
  [[ "$ports" == *" ${want##*:} "* ]] || fail "Service ${want%%:*} must expose port ${want##*:}, got [${ports# }]"
done

# --- Distributed mode: shared object store, no filesystem "buckets" ---
assert_contains DIST_OUT 'name: test-minio' \
  "distributed mode must deploy the bundled MinIO"
assert_not_contains DIST_OUT 'image: "\?quay.io/minio/' \
  "bundled MinIO must not use quay.io/minio images (no longer publicly pullable)"
assert_contains DIST_OUT 'image: "\?pgsty/silo:' \
  "bundled MinIO must use the pgsty/silo image"
assert_contains DIST_OUT 'bucket_name: mimir-tsdb' \
  "distributed blocks storage must point at the MinIO bucket"
assert_not_contains DIST_OUT 'dir: /data/mimir-blocks' \
  "distributed mode must not use filesystem blocks storage (issue #22)"
assert_contains DIST_OUT 'compactor_blocks_retention_period: 30d' \
  "distributed config must bound retention (issue #22)"

# --- Mode-aware endpoints ---
assert_contains DEFAULT_OUT 'url: http://test-mimir:8080/prometheus' \
  "default datasource must point at the monolithic Mimir service"
assert_contains DEFAULT_OUT 'endpoint: http://test-mimir.default.svc.cluster.local:8080/otlp' \
  "default OTel exporter must point at the monolithic Mimir service"
assert_not_contains DEFAULT_OUT 'test-mimir-gateway' \
  "default mode must not reference the distributed gateway anywhere"
assert_contains DIST_OUT 'url: http://test-mimir-gateway:80/prometheus' \
  "distributed datasource must point at the mimir gateway"
assert_contains DIST_OUT 'endpoint: http://test-mimir-gateway.default.svc.cluster.local:80/otlp' \
  "distributed OTel exporter must point at the mimir gateway"

# --- OTel override pipelines set only exporters (issue #30) ---
# The collector replaces lists when merging --config files, so restating
# processors or receivers here would clobber NIC's rendered lists (and drop
# the k8sattributes processor its kubernetesAttributes preset injects).
# One exception (spec Q42): while Promtail runs, logs also sets
# receivers: [otlp], which drops NIC's filelog so no line is shipped twice.
# relay_of <var-name>: the override's relay.yaml
relay_of() { yq 'select(.kind == "ConfigMap" and .metadata.name == "opentelemetry-collector-overrides") | .data."relay.yaml"' <<<"${!1}"; }
# pipeline_keys <var-name> <pipeline>: sorted keys of one override pipeline
pipeline_keys() { relay_of "$1" | yq ".service.pipelines.$2 | keys | sort | join(\",\")"; }
promtail_objects() { yq -N 'select((.metadata.name // "") | test("promtail")) | .kind + "/" + .metadata.name' <<<"${!1}"; }

OFF_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set promtail.enabled=false)"
NULL_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set promtail.enabled=null)"
# Helm's "Condition path 'promtail.enabled' ... returned non-bool value" warning is expected here.
STR_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set-string promtail.enabled=false)"

for mode_out in DEFAULT_OUT DIST_OUT NULL_OUT STR_OUT; do
  [ "$(pipeline_keys "$mode_out" logs)" = "exporters,receivers" ] || fail "${mode_out}: logs must set exporters and receivers while Promtail is on"
  [ "$(relay_of "$mode_out" | yq '.service.pipelines.logs.receivers | join(",")')" = "otlp" ] || fail "${mode_out}: logs receivers must be exactly [otlp] while Promtail is on"
done
for mode_out in DEFAULT_OUT DIST_OUT NULL_OUT STR_OUT OFF_OUT; do
  for p in traces metrics; do [ "$(pipeline_keys "$mode_out" $p)" = "exporters" ] || fail "${mode_out}: $p must set only exporters (issue #30)"; done
done
[ "$(pipeline_keys OFF_OUT logs)" = "exporters" ] || fail "promtail.enabled=false: logs must set only exporters"
[ -z "$(promtail_objects OFF_OUT)" ] || fail "promtail.enabled=false must render no Promtail objects, got: $(promtail_objects OFF_OUT | xargs)"
for mode_out in NULL_OUT STR_OUT; do
  [ "$(yq -N 'select(.kind == "ClusterRoleBinding" and .roleRef.name == "test-promtail-discovery") | .subjects[0].name' <<<"${!mode_out}")" = "test-promtail" ] \
    || fail "${mode_out}: Promtail, its discovery role and binding must stay when promtail.enabled is unset or not a bool"
  [ -n "$(yq -N 'select(.kind == "DaemonSet" and .metadata.name == "test-promtail") | .metadata.name' <<<"${!mode_out}")" ] || fail "${mode_out}: Promtail DaemonSet must render"
done

# --- StatefulSet claim templates name their apiVersion and kind ---
# The API server adds both to a stored claim template. Argo CD's server-side
# apply diff does not add them back to the rendered one, so a template
# without them shows its StatefulSet OutOfSync forever.
for mode_out in DEFAULT_OUT DIST_OUT; do
  missing="$(yq -N 'select(.kind == "StatefulSet") | select([.spec.volumeClaimTemplates[]? | select(.apiVersion != "v1" or .kind != "PersistentVolumeClaim")] | length > 0) | .metadata.name' <<<"${!mode_out}")"
  [ -z "$missing" ] || fail "${mode_out}: volumeClaimTemplates must set apiVersion v1 and kind PersistentVolumeClaim in: ${missing//$'\n'/, }"
done

# --- Grafana admin password (issue #11) ---
# No install may come up with a password that is published in this repo.
# secret_password <var-name> <secret-name>: decoded admin password, or "".
secret_password() {
  yq -N "select(.kind == \"Secret\" and .metadata.name == \"$2\") | .data.\"admin-password\" // \"\"" <<<"${!1}" | base64 -d
}

for mode_out in DEFAULT_OUT DIST_OUT; do
  password="$(secret_password "$mode_out" test-grafana-admin)"
  [ "${#password}" -ge 32 ] || fail "${mode_out}: test-grafana-admin must hold a generated password of 32+ characters"
done
[ "$(secret_password DEFAULT_OUT test-grafana-admin)" != "$(secret_password DIST_OUT test-grafana-admin)" ] \
  || fail "the generated Grafana admin password must differ between installs"

known="$(yq -N 'select(.kind == "Secret") | select(.data."admin-password" == "YWRtaW4=") | .metadata.name' <<<"$DEFAULT_OUT")"
[ -z "$known" ] || fail "default render must not contain the password \"admin\", found in Secret: ${known}"

# Every container that signs in must read the new Secret. The old one
# (<release>-grafana) holds "admin" on clusters installed before this change.
refs="$(yq -N 'select(.kind == "Deployment" and .metadata.name == "test-grafana") | .spec.template.spec | [.containers[], .initContainers[]] | .[].env[]? | select(.valueFrom.secretKeyRef.key == "admin-password") | .valueFrom.secretKeyRef.name' <<<"$DEFAULT_OUT" | sort -u)"
[ "$refs" = "test-grafana-admin" ] || fail "Grafana must read its admin password only from test-grafana-admin, got [${refs}]"

# An existing database ignores the Secret, so the hook has to replace "admin".
hook="$(yq -N 'select(.kind == "Deployment" and .metadata.name == "test-grafana") | .spec.template.spec.containers[] | select(.name == "grafana") | .lifecycle.postStart.exec.command | join(" ")' <<<"$DEFAULT_OUT")"
grep -q '/api/user/password' <<<"$hook" || fail "Grafana must replace a stored \"admin\" password in a postStart hook"
grep -q '"http://localhost:$port"' <<<"$hook" && grep -q 'GF_SERVER_HTTP_PORT:-3000}' <<<"$hook" \
  || fail "the password hook must call Grafana on port 3000 by default"
PORT_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false \
  --set 'grafana.grafana\.ini.server.http_port=3001' --set 'grafana.grafana\.ini.server.protocol=https')"
grep -q 'GF_SERVER_HTTP_PORT:-3001}' <<<"$PORT_OUT" && grep -q 'GF_SERVER_PROTOCOL:-https}' <<<"$PORT_OUT" \
  || fail "the password hook must follow Grafana's configured port and protocol"
if yq -N 'select(.kind == "Deployment" and .metadata.name == "test-grafana") | .spec.template.spec.containers[] | select(.name == "grafana-sc-dashboard") | .env[].name' <<<"$DEFAULT_OUT" | grep -q '^REQ_URL$'; then
  fail "the dashboard sidecar must not ask Grafana to reload: that needs the admin password"
fi
PERSIST_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set grafana.persistence.enabled=true)"
yq -N 'select(.kind == "Deployment" and .metadata.name == "test-grafana") | .spec.template.spec.initContainers[] | select(.name == "init-chown-data") | .securityContext.capabilities.add[]' <<<"$PERSIST_OUT" \
  | grep -q '^DAC_OVERRIDE$' || fail "init-chown-data needs DAC_OVERRIDE, or a persistent Grafana cannot restart"

# The datasource sidecar watches forever, so as a plain init container it would
# keep Grafana from ever starting.
policy="$(yq -N 'select(.kind == "Deployment" and .metadata.name == "test-grafana") | .spec.template.spec.initContainers[] | select(.name == "grafana-init-sc-datasources") | .restartPolicy' <<<"$DEFAULT_OUT")"
[ "$policy" = "Always" ] || fail "the datasource init container must be a native sidecar (restartPolicy Always), got [${policy}]"

EXPLICIT_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set grafana.adminPassword=chosen-by-user)"
[ "$(secret_password EXPLICIT_OUT test-grafana-admin)" = "chosen-by-user" ] \
  || fail "grafana.adminPassword must be used when set"

BYO_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set grafana.admin.existingSecret=my-secret)"
assert_not_contains BYO_OUT 'name: test-grafana-admin$' \
  "a user-supplied grafana.admin.existingSecret must replace the generated Secret"

# assert_render_fails <message> <expected error> <helm args...>
assert_render_fails() {
  local message="$1" expected="$2" out; shift 2
  if out="$(helm template test "$CHART" --set nebariapp.enabled=false "$@" 2>&1)"; then fail "$message"; fi
  grep -q -- "$expected" <<<"$out" || fail "${message} (failed for another reason: ${out})"
}
assert_render_fails "grafana.adminPassword=admin must be refused" \
  'grafana.adminPassword must not be "admin"' --set grafana.adminPassword=admin
assert_render_fails "an empty grafana.admin.existingSecret must be refused" \
  'grafana.admin.existingSecret must not be empty' --set grafana.admin.existingSecret=

assert_render_fails "Kubernetes without native sidecars must be refused" \
  'incompatible with Kubernetes' --kube-version 1.28.0

# --- No component can read Secrets through RBAC ---
# A pod that can list Secrets hands every credential in reach to whoever takes
# it over, and Grafana is on a public hostname.
# Matched with test(), because yq treats "*" in == as a wildcard.
secret_readers() {
  yq -N 'select(.kind == "ClusterRole" or .kind == "Role") | select((.rules // []) | any_c((.resources // []) | any_c(test("^(secrets|[*])$")))) | .kind + "/" + .metadata.name' <<<"${!1}"
}
for mode_out in DEFAULT_OUT DIST_OUT AUDIT_OUT; do
  readers="$(secret_readers "$mode_out")"
  [ -z "$readers" ] || fail "${mode_out}: no role may grant access to Secrets, got: ${readers//$'\n'/, }"
done

# Nor through permissions that lead to them: changing workloads, running commands in pods, minting
# tokens, taking on other roles, or a binding to a role the chart does not define.
indirect_readers() {
  yq -N 'select(.kind == "ClusterRole" or .kind == "Role") | select((.rules // []) | any_c(((.resources // []) | any_c(test("^(nodes/proxy|pods/exec|pods/attach|serviceaccounts/token|.*/[*])$"))) or ((.verbs // []) | any_c(test("^(bind|escalate|impersonate|[*])$"))))) | .kind + "/" + .metadata.name' <<<"${!1}"
}
for mode_out in DEFAULT_OUT DIST_OUT AUDIT_OUT; do
  readers="$(indirect_readers "$mode_out")"
  readers+="$(yq -N 'select(.kind == "ClusterRole" or .kind == "Role") | select(.metadata.name != "test-nebari-lgtm-pack-otel-rollout") | select((.rules // []) | any_c((.verbs // []) | any_c(test("^(create|update|patch|delete|deletecollection)$")))) | .kind + "/" + .metadata.name' <<<"${!mode_out}")"
  [ -z "$readers" ] || fail "${mode_out}: no role may grant a way around its own permissions, got: ${readers//$'\n'/, }"
  foreign="$(comm -13 \
    <(yq -N 'select(.kind == "ClusterRole" or .kind == "Role") | .kind + "/" + .metadata.name' <<<"${!mode_out}" | sort -u) \
    <(yq -N 'select(.kind == "ClusterRoleBinding" or .kind == "RoleBinding") | .roleRef.kind + "/" + .roleRef.name' <<<"${!mode_out}" | sort -u))"
  [ -z "$foreign" ] || fail "${mode_out}: bindings must use roles from this chart, got: ${foreign//$'\n'/, }"
done

# Our copy of the collectors must follow the subchart when it is bumped.
collectors() { yq "$1 | .[]" | grep -v '^secrets$' | sort; }
diff <(tar xzOf "$(subchart_tgz kube-state-metrics)" kube-state-metrics/values.yaml | collectors .collectors) \
     <(collectors '.["kube-state-metrics"].collectors' < "$CHART/values.yaml") \
  || fail "kube-state-metrics.collectors must be the subchart's list without secrets"

# Monolithic Mimir runs the same release as the mimir-distributed subchart.
[ "$(yq '.mimir.image.tag' < "$CHART/values.yaml")" = "$(tar xzOf "$(subchart_tgz mimir-distributed)" mimir-distributed/Chart.yaml | yq '.appVersion')" ] \
  || fail "mimir.image.tag must be the mimir-distributed subchart's appVersion"

# The two Loki charts' helpers, as reviewed. Helm keeps one set of named
# templates for all subcharts: with audit on, the shared Loki's chart (parsed
# last) serves its `define`s to the audit Loki's templates too. A bump of either
# Loki chart changes what both Lokis render, so it fails here until someone has
# read the helper diff (`diff -r` of the two charts' templates/**/_*.tpl) and
# checked the audit Loki's templates against the shared chart's helpers.
# sha256sum, or macOS's shasum -a 256, which prints the same.
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
loki_helpers_sum() {
  tar tzf "$1" | grep -E '^loki/templates/(.*/)?_[^/]*\.tpl$' | LC_ALL=C sort \
    | while read -r f; do echo "$f"; tar xzOf "$1" "$f"; done | sha256 | cut -d' ' -f1
}
# One version=sum pair per line, not an associative array: macOS ships bash 3.2.
reviewed_loki_helpers='
22.5.0=e86e34b4125dc981b07b8a076fd51d03cb402e82c0fa49121b71c14e6493f3b1
22.6.0=e86e34b4125dc981b07b8a076fd51d03cb402e82c0fa49121b71c14e6493f3b1
'
for tgz in "$CHART"/charts/loki-*.tgz; do
  version="$(basename "$tgz" .tgz)"; version="${version#loki-}"
  reviewed="$(awk -F= -v v="$version" '$1 == v { print $2 }' <<<"$reviewed_loki_helpers")"
  [ "$(loki_helpers_sum "$tgz")" = "$reviewed" ] \
    || fail "Loki chart ${version}'s helpers are not the reviewed ones: named templates are shared across subcharts, so read the helper diff between the two vendored Loki charts, then update reviewed_loki_helpers"
done
[ "$(awk -F= 'NF { print $1 }' <<<"$reviewed_loki_helpers" | sort | xargs)" = "$(cd "$CHART/charts" && ls loki-*.tgz | sed 's/^loki-//; s/\.tgz$//' | sort | xargs)" ] \
  || fail "reviewed_loki_helpers must list exactly the vendored Loki charts"

# Grafana still needs ConfigMaps in every namespace, bound to the account it uses.
configmap_binding() {
  yq -N 'select(.kind == "ClusterRoleBinding" and .roleRef.name == "test-grafana-configmaps") | .subjects[0].name' <<<"${!1}"
}
[ "$(configmap_binding DEFAULT_OUT)" = "test-grafana" ] \
  || fail "Grafana's service account must be bound to the ConfigMap reader role"
SA_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set grafana.serviceAccount.name=custom-sa)"
[ "$(configmap_binding SA_OUT)" = "custom-sa" ] \
  || fail "the ConfigMap reader role must follow grafana.serviceAccount.name"

# A sidecar that also watches Secrets would fail without permission to, so this
# covers the ones that are off by default too.
SIDECARS_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set grafana.sidecar.alerts.enabled=true \
  --set grafana.sidecar.plugins.enabled=true --set grafana.sidecar.notifiers.enabled=true)"
watched="$(yq -N 'select(.kind == "Deployment" and .metadata.name == "test-grafana") | .spec.template.spec | [.containers[], .initContainers[]] | .[].env[]? | select(.name == "RESOURCE") | .value' <<<"$SIDECARS_OUT" | sort | uniq -c | xargs)"
[ "$watched" = "5 configmap" ] || fail "all five Grafana sidecars must watch only ConfigMaps, got [${watched}]"

# Upstream's RBAC stays available for anyone who opts back in, without ours.
OPTIN_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set grafana.rbac.create=true)"
assert_not_contains OPTIN_OUT 'name: test-grafana-configmaps' \
  "grafana.rbac.create=true must replace the ConfigMap reader role"

# Installs that had narrowed or turned off the subchart's RBAC keep that.
NAMESPACED_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set grafana.rbac.namespaced=true \
  --set 'grafana.rbac.extraRoleRules[0].apiGroups[0]=' --set 'grafana.rbac.extraRoleRules[0].resources[0]=events' --set 'grafana.rbac.extraRoleRules[0].verbs[0]=list')"
[ "$(yq -N 'select(.metadata.name == "test-grafana-configmaps") | .kind + ":" + (.metadata.namespace // "cluster")' <<<"$NAMESPACED_OUT" | xargs)" = "Role:default RoleBinding:default" ] \
  || fail "grafana.rbac.namespaced=true must limit Grafana to its own namespace"
[ "$(yq -N 'select(.metadata.name == "test-grafana-configmaps" and .kind == "Role") | .rules[].resources[]' <<<"$NAMESPACED_OUT" | xargs)" = "configmaps events" ] \
  || fail "grafana.rbac.extraRoleRules must be kept"
# The subchart ignores extraRoleRules unless namespaced, so they must not start to count.
UNUSED_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false \
  --set 'grafana.rbac.extraRoleRules[0].apiGroups[0]=' --set 'grafana.rbac.extraRoleRules[0].resources[0]=events' --set 'grafana.rbac.extraRoleRules[0].verbs[0]=list')"
[ -z "$(yq -N 'select(.kind == "Role" and .metadata.name == "test-grafana-configmaps") | .metadata.name' <<<"$UNUSED_OUT")" ] \
  || fail "grafana.rbac.extraRoleRules must have no effect without grafana.rbac.namespaced"
NO_RBAC_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set rbac.grafana.create=false --set rbac.promtail.create=false)"
[ -z "$(yq -N 'select(.kind == "ClusterRoleBinding" or .kind == "RoleBinding") | select(.subjects[0].name | test("grafana|promtail")) | .metadata.name' <<<"$NO_RBAC_OUT")" ] \
  || fail "rbac.<component>.create=false must leave Grafana and Promtail without RBAC"
[ "$(yq -N 'select(.kind == "ClusterRoleBinding" and .roleRef.name == "test-promtail-discovery") | .subjects[0].name' <<<"$DEFAULT_OUT")" = "test-promtail" ] \
  || fail "Promtail's service account must be bound to its discovery role"

if reuse_err="$(helm template test "$CHART" --set nebariapp.enabled=false --set rbac.defaultsLoaded=null \
  --set rbac.grafana.create=false --set rbac.promtail.create=false 2>&1 >/dev/null)"; then
  fail "an upgrade that reuses values from before 0.3.1 must not render"
fi
grep -q 'reset-then-reuse-values' <<<"$reuse_err" || fail "the error for reused values must say what to do, got: ${reuse_err}"

# --- The audit Loki (audit.enabled) ---
# A second Loki that holds only audit events. It shares no object with the
# shared Loki, keeps a year, refuses deletion, and nothing else changes when
# it is turned on.

# Off (the default) renders nothing of it.
assert_not_contains DEFAULT_OUT 'audit' "audit.enabled=false must render nothing of the audit Loki"

audit_sts='select(.kind == "StatefulSet" and .metadata.name == "test-audit-loki")'
[ -n "$(yq -N "$audit_sts | .metadata.name" <<<"$AUDIT_OUT")" ] \
  || fail "audit.enabled=true must render the audit Loki StatefulSet test-audit-loki"

# With it on, the rest of the render is byte for byte what it is with it off:
# the shared Loki, Promtail, Grafana's data sources and the override of NIC's
# collector included. The admin password is fixed so both renders hold the same.
SAME_OFF="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set grafana.adminPassword=fixed-for-diff)"
SAME_ON="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set grafana.adminPassword=fixed-for-diff \
  --set audit.enabled=true)"
[ -n "$(docs_from SAME_ON "$AUDIT_SOURCES")" ] || fail "the audit Loki's objects must be found by their Source path"
new_objects="$(docs_except SAME_ON "$AUDIT_SOURCES" | jq -r '.kind + "/" + .metadata.name' | sort)"
[ "$new_objects" = "$(docs_except SAME_OFF '^$' | jq -r '.kind + "/" + .metadata.name' | sort)" ] \
  || fail "audit.enabled=true may only add the audit Loki's objects"
diff <(docs_except SAME_ON "$AUDIT_SOURCES") <(docs_except SAME_OFF '^$') >/dev/null \
  || fail "audit.enabled=true must leave every other object byte for byte the same"
# Nothing else comes with it: not Loki's rollout-operator, nor its webhooks
# (helm/helm#11484 renders them when one chart version is a dependency twice).
extra="$(docs_except AUDIT_OUT "$AUDIT_SOURCES" | jq -r '.kind + "/" + .metadata.name' | sort -u \
  | comm -23 - <(docs_except DEFAULT_OUT '^$' | jq -r '.kind + "/" + .metadata.name' | sort -u))"
[ -z "$extra" ] || fail "audit.enabled=true must add only the audit Loki's objects, got: ${extra//$'\n'/, }"
[ "$(yq -N "$audit_sts | .spec.template.spec.containers[0].image" <<<"$AUDIT_OUT")" \
  = "$(yq -N 'select(.kind == "StatefulSet" and .metadata.name == "test-loki") | .spec.template.spec.containers[0].image' <<<"$AUDIT_OUT")" ] \
  || fail "the audit Loki must run the shared Loki's image"
for name in test-nebari-lgtm-pack-datasources opentelemetry-collector-overrides; do
  [ -n "$(yq -N "select(.metadata.name == \"$name\") | .metadata.name" <<<"$SAME_ON")" ] \
    || fail "the comparison must cover ${name}"
done
[ -z "$(yq -N 'select(.kind == "ConfigMap" and .metadata.name == "test-nebari-lgtm-pack-datasources") | .data | .. | select(tag == "!!str") | select(test("audit"))' <<<"$AUDIT_OUT")" ] \
  || fail "Grafana must get no data source for the audit Loki"

# The shared Loki's own objects are byte for byte the same with audit on and
# off, also for values where two Loki charts' helpers have differed. Helm keeps
# one set of named templates for all subcharts, so the chart parsed last serves
# its `define`s to both Lokis (see the comment at the alias in Chart.yaml).
shared_loki_cases=(
  "defaults|"
  "dev/values.yaml|--values $CHART/../dev/values.yaml"
  "loki.chunksCache.enabled|--set loki.chunksCache.enabled=true"
  "loki.commonLabels|--set loki.commonLabels.team=obs"
  "a repository with a dot after its first segment|--set loki.loki.image.repository=org/my.loki"
)
for case in "${shared_loki_cases[@]}"; do
  label="${case%%|*}"; read -r -a extra_args <<<"${case#*|}"
  # ${a[@]+"${a[@]}"}: with set -u, bash before 4.4 refuses an empty array.
  CASE_OFF="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false ${extra_args[@]+"${extra_args[@]}"})"
  CASE_ON="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false ${extra_args[@]+"${extra_args[@]}"} --set audit.enabled=true)"
  off_loki="$(docs_from CASE_OFF '^nebari-lgtm-pack/charts/loki/')"
  [ -n "$off_loki" ] || fail "${label}: the comparison must find the shared Loki's objects"
  diff <(echo "$off_loki") <(docs_from CASE_ON '^nebari-lgtm-pack/charts/loki/') >/dev/null \
    || fail "${label}: turning audit on must not change the shared Loki's objects (the shared Loki's chart must be parsed last: see Chart.yaml)"
done

# No two objects share kind, namespace and name (F6).
dupes="$(yq -N '.kind + "/" + (.metadata.namespace // "") + "/" + .metadata.name' <<<"$AUDIT_OUT" | sort | uniq -d)"
[ -z "$dupes" ] || fail "with audit.enabled no two objects may share kind, namespace and name: ${dupes//$'\n'/, }"

# No Service of one Loki selects the other's pods.
# Each is told apart by its app.kubernetes.io/name label: loki or audit-loki.
pods_json="$(yq -o json -I0 'select(.kind == "StatefulSet" or .kind == "Deployment" or .kind == "DaemonSet") | {"name": .metadata.name, "labels": .spec.template.metadata.labels}' <<<"$AUDIT_OUT")"
svc_json="$(yq -o json -I0 'select(.kind == "Service" and .spec.selector != null) | {"name": .metadata.name, "labels": (.metadata.labels // {}), "selector": .spec.selector}' <<<"$AUDIT_OUT")"
crossed="$(jq -rn --slurpfile pods <(printf '%s\n' "$pods_json") --slurpfile svcs <(printf '%s\n' "$svc_json") '
  def loki: .["app.kubernetes.io/name"] as $n | if $n == "loki" or $n == "audit-loki" then $n else null end;
  $svcs[] as $s | $pods[] as $p
  | select(($s.selector | to_entries) | all(. as $e | $p.labels[$e.key] == $e.value))
  | ($s.labels | loki) as $sl | ($p.labels | loki) as $pl
  | select(($sl != null or $pl != null) and $sl != $pl)
  | $s.name + " (" + ($sl // "neither Loki") + ") selects " + $p.name + " (" + ($pl // "neither Loki") + ")"')"
[ -z "$crossed" ] || fail "a Service of one Loki selects the other's pods: ${crossed//$'\n'/, }"
[ -n "$(jq -rn --slurpfile svcs <(printf '%s\n' "$svc_json") '$svcs[] | select(.name == "test-audit-loki") | .name')" ] \
  || fail "the audit Loki must have its Service test-audit-loki"

# No canary and no chart test of the audit Loki (F6).
extra="$( { docs_from AUDIT_OUT '^nebari-lgtm-pack/charts/lokiAudit/' \
    | jq -r 'select((.metadata.labels."app.kubernetes.io/component" // "") == "canary" or ((.metadata.annotations."helm.sh/hook" // "") | test("test"))) | .kind + "/" + .metadata.name'
  docs_from AUDIT_OUT '^nebari-lgtm-pack/charts/lokiAudit/templates/(loki-canary|tests)/' | jq -r '.kind + "/" + .metadata.name'; } | sort -u)"
[ -z "$extra" ] || fail "the audit Loki must render no canary or chart test, got: ${extra//$'\n'/, }"
[ "$(yq -N 'select(.metadata.annotations."helm.sh/hook" == "test") | .metadata.name' <<<"$AUDIT_OUT" | sort | xargs)" \
  = "$(yq -N 'select(.metadata.annotations."helm.sh/hook" == "test") | .metadata.name' <<<"$DEFAULT_OUT" | sort | xargs)" ] \
  || fail "audit.enabled must add no chart test"

# A persistent volume, and no render without one (2F7, Q66).
[ "$(yq -N "$audit_sts | .spec.volumeClaimTemplates[].metadata.name" <<<"$AUDIT_OUT")" = "storage" ] \
  || fail "the audit Loki must keep its data on a persistent volume"
assert_render_fails "the audit Loki without a persistent volume must be refused" \
  'lokiAudit.singleBinary.persistence.enabled must be true' \
  --set audit.enabled=true --set lokiAudit.singleBinary.persistence.enabled=false

# Its volume outlives the StatefulSet: turning audit off, uninstalling or
# scaling to 0 keeps every stored event (Rollout: the storage is kept).
retention="$(yq -o json -I0 "$audit_sts | .spec.persistentVolumeClaimRetentionPolicy // {}" <<<"$AUDIT_OUT")"
grep -q 'Delete' <<<"$retention" && fail "the audit Loki's volume must not be deleted with its StatefulSet, got ${retention}"
assert_render_fails "an audit Loki whose volume is deleted with it must be refused" \
  'lokiAudit.singleBinary.persistence.enableStatefulSetAutoDeletePVC must be false' \
  --set audit.enabled=true --set lokiAudit.singleBinary.persistence.enableStatefulSetAutoDeletePVC=true

# Single binary only, and no caches: its NetworkPolicy selects single-binary pods.
assert_render_fails "an audit Loki that is not a single binary must be refused" \
  'lokiAudit.deploymentMode must be Monolithic' \
  --set audit.enabled=true --set lokiAudit.deploymentMode=SimpleScalable
# SingleBinary, the Loki chart's old name for Monolithic, is accepted and renders the same.
SAME_ON_SB="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false \
  --set grafana.adminPassword=fixed-for-diff --set audit.enabled=true --set lokiAudit.deploymentMode=SingleBinary)"
# Both sides are captured: Helm 4 ends its output with an extra newline, which $(...) strips.
diff <(echo "$SAME_ON") <(echo "$SAME_ON_SB") >/dev/null \
  || fail "lokiAudit.deploymentMode=SingleBinary must render what Monolithic renders"
for cache in chunksCache resultsCache; do
  assert_render_fails "an audit Loki with lokiAudit.${cache} must be refused" \
    'lokiAudit.chunksCache.enabled and lokiAudit.resultsCache.enabled must be false' \
    --set audit.enabled=true --set "lokiAudit.${cache}.enabled=true"
done

# audit.enabled as a string reads as on in templates, but Helm's condition
# ignores a value that is not a boolean, so the audit Loki is not rendered.
assert_render_fails "audit.enabled as a string must be refused with its own message" \
  'audit.enabled must be the boolean true' --set-string audit.enabled=true

# Its settings (Q44, Q76, Q77, 2F2, 2F4).
audit_config="$(yq 'select(.kind == "ConfigMap" and .metadata.name == "audit-loki") | .data."config.yaml"' <<<"$AUDIT_OUT")"
[ -n "$audit_config" ] || fail "the audit Loki must render its ConfigMap audit-loki"
check_setting() {
  local got; got="$(yq -o json -I0 "$1" <<<"$audit_config")"
  [ "$got" = "$2" ] || fail "audit Loki setting $1 must be $2, got ${got}"
}
check_setting '.ingester.max_chunk_age' '"48h"'                       # out-of-order window: half of it, 24h
check_setting '.querier.query_ingesters_within' '0'
check_setting '.limits_config.retention_period' '"8760h"'
check_setting '.compactor.retention_enabled' 'true'
check_setting '.limits_config.deletion_mode' '"disabled"'
check_setting '.limits_config.reject_old_samples' 'true'
check_setting '.limits_config.reject_old_samples_max_age' '"8784h"'
check_setting '.limits_config.max_query_length' '"8800h"'
check_setting '.limits_config.split_queries_by_interval' '"24h"'
check_setting '.limits_config.query_timeout' '"25s"'                  # below the audit route's 30s
check_setting '.limits_config.discover_service_name' '[]'
check_setting '.limits_config.discover_log_levels' 'false'
check_setting '.limits_config.otlp_config.resource_attributes.ignore_defaults' 'true'
check_setting '.limits_config.otlp_config.resource_attributes.attributes_config' '[{"action":"index_label","attributes":["app"]}]'
check_setting '.auth_enabled' 'false'
check_setting '.memberlist.abort_if_cluster_join_fails' 'false'       # as the shared Loki: a slow start must not crash-loop it

# It waits before it listens, so its network policy applies first (Q78).
first_init="$(yq -N "$audit_sts | .spec.template.spec.initContainers[0] | .name + \" \" + (.command | join(\" \"))" <<<"$AUDIT_OUT")"
grep -q '^wait-for-network-policy sleep [0-9][0-9]*$' <<<"$first_init" \
  || fail "the audit Loki must wait in an init container before it listens, got [${first_init}]"

# Its rules sidecar is off, as the shared Loki's is.
containers="$(yq -N "$audit_sts | .spec.template.spec.containers[].name" <<<"$AUDIT_OUT" | xargs)"
[ "$containers" = "loki" ] || fail "the audit Loki must run only Loki, no rules sidecar, got [${containers}]"

# Only the audit collector and the gateway's proxy may connect (Q78, journey 6).
audit_np='select(.kind == "NetworkPolicy" and .metadata.name == "test-audit-loki")'
[ "$(yq -N "$audit_np | .spec.podSelector.matchLabels | to_entries | sort_by(.key) | map(.key + \"=\" + .value) | join(\",\")" <<<"$AUDIT_OUT")" \
  = "app.kubernetes.io/component=single-binary,app.kubernetes.io/instance=test,app.kubernetes.io/name=audit-loki" ] \
  || fail "the audit Loki's NetworkPolicy must select exactly its pods"
[ "$(yq -N "$audit_np | .spec.policyTypes | join(\",\")" <<<"$AUDIT_OUT")" = "Ingress" ] \
  || fail "the audit Loki's NetworkPolicy must restrict ingress"
peers="$(yq -o json -I0 "$audit_np | .spec.ingress" <<<"$AUDIT_OUT" | jq -cS .)"
expected_peers='[{"from":[{"podSelector":{"matchLabels":{"app.kubernetes.io/instance":"test","app.kubernetes.io/name":"audit-collector"}}}],"ports":[{"port":3100,"protocol":"TCP"}]},{"from":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"envoy-gateway-system"}},"podSelector":{"matchLabels":{"app.kubernetes.io/component":"proxy","app.kubernetes.io/managed-by":"envoy-gateway"}}}],"ports":[{"port":3100,"protocol":"TCP"}]},{"from":[{"podSelector":{"matchLabels":{"app.kubernetes.io/instance":"test","app.kubernetes.io/name":"audit-loki"}}}],"ports":[{"port":7946,"protocol":"TCP"},{"port":9095,"protocol":"TCP"}]}]'
[ "$peers" = "$expected_peers" ] || fail "the audit Loki's NetworkPolicy must admit only the collector and the gateway's proxy to 3100, and itself to 7946 and 9095, got ${peers}"
NP_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set audit.enabled=true \
  --set 'audit.lokiAccess.gateway.namespaceSelector.matchLabels.kubernetes\.io/metadata\.name=gw' \
  --set 'audit.lokiAccess.collector.podSelector.matchLabels.app=c')"
[ "$(yq -o json -I0 "$audit_np | .spec.ingress[0:2] | map(.from[0])" <<<"$NP_OUT" | jq -cS .)" \
  = '[{"podSelector":{"matchLabels":{"app":"c","app.kubernetes.io/instance":"test","app.kubernetes.io/name":"audit-collector"}}},{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"gw"}},"podSelector":{"matchLabels":{"app.kubernetes.io/component":"proxy","app.kubernetes.io/managed-by":"envoy-gateway"}}}]' ] \
  || fail "the collector and gateway selectors must follow audit.lokiAccess"

# A release name the two Lokis would share is refused (loki.fullname
# collapses to the release name when it contains the Loki's name).
if out="$(helm template my-audit-loki "$CHART" --set nebariapp.enabled=false --set audit.enabled=true 2>&1)"; then
  fail "a release name that gives both Lokis one name must be refused"
fi
grep -q 'the audit Loki and the shared Loki would both be named' <<<"$out" \
  || fail "the refused release name must say why (failed for another reason: ${out})"
helm template audit-loki-x "$CHART" --set nebariapp.enabled=false >/dev/null \
  || fail "that check must not run with audit.enabled=false"

# --- The audit collector (audit.sources) ---
# An application listed as a source can send events in the format and nothing
# else, under a name it cannot choose, and gets the audit Loki's own answer back.

# With no source listed there is nothing to receive: the collector refuses a
# config with no pipeline, so none of it renders.
[ -z "$(docs_from AUDIT_OUT '^nebari-lgtm-pack/templates/audit/collector')" ] \
  || fail "audit.enabled=true with no audit.sources must render no audit collector"

SOURCES='[{"namespace":"tapas","app":"tapas","format":"v1","port":4318},{"namespace":"other-ns","app":"other","format":"v1","port":4319}]'
SRC_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false \
  --set audit.enabled=true --set-json "audit.sources=${SOURCES}")"
collector_ds='select(.kind == "DaemonSet" and .metadata.name == "test-audit-collector")'
[ -n "$(yq -N "$collector_ds | .metadata.name" <<<"$SRC_OUT")" ] \
  || fail "audit.sources must render the audit collector DaemonSet test-audit-collector"
collector_pod="$(yq -o json -I0 "$collector_ds | .spec.template" <<<"$SRC_OUT")"
collector_config="$(yq 'select(.kind == "ConfigMap" and .metadata.name == "test-audit-collector") | .data."config.yaml"' <<<"$SRC_OUT")"
[ -n "$collector_config" ] || fail "the audit collector must render its config in the ConfigMap test-audit-collector"
cfg() { yq -o json -I0 "$1" <<<"$collector_config"; }

# Its pods carry exactly the labels the audit Loki's NetworkPolicy admits.
[ "$(jq -c '.metadata.labels | {"app.kubernetes.io/name", "app.kubernetes.io/instance"}' <<<"$collector_pod")" \
  = '{"app.kubernetes.io/name":"audit-collector","app.kubernetes.io/instance":"test"}' ] \
  || fail "the audit collector's pods must be labelled app.kubernetes.io/name=audit-collector and this release's instance"
admitted="$(yq -o json -I0 'select(.kind == "NetworkPolicy" and .metadata.name == "test-audit-loki") | .spec.ingress[0].from[0].podSelector.matchLabels' <<<"$SRC_OUT")"
[ "$(jq -n --argjson want "$admitted" --argjson pod "$collector_pod" '$want | to_entries | all(.value == $pod.metadata.labels[.key])')" = "true" ] \
  || fail "the audit Loki's NetworkPolicy must admit the audit collector's pods"
[ "$(yq -N "$collector_ds | .spec.template.spec.containers[0].image" <<<"$SRC_OUT")" = "docker.io/otel/opentelemetry-collector-k8s:0.167.0" ] \
  || fail "the audit collector must run the pinned image otel/opentelemetry-collector-k8s:0.167.0"
[ -n "$(jq -r '.metadata.annotations."checksum/config" // ""' <<<"$collector_pod")" ] \
  || fail "the audit collector's pods must roll when its config changes"

# Each source has its own receiver on its own port, and nothing else listens for events.
[ "$(cfg '.receivers' | jq -cS .)" = '{"otlp/other":{"protocols":{"http":{"endpoint":"0.0.0.0:4319"}}},"otlp/tapas":{"protocols":{"http":{"endpoint":"0.0.0.0:4318"}}}}' ] \
  || fail "each source must have one OTLP/HTTP receiver on its own port, got $(cfg '.receivers')"

# app is a constant of the port: the receiver's pipeline sets it, after dropping
# every resource attribute the sender gave.
v1_rules="audit_version.value id.pattern time.required action.pattern result.value outcome.pattern operation.pattern count.range bytes.range actor.kind.value actor.component.system_only actor.component.pattern actor.subject.pattern via.kind.value via.token_id.pattern object.kind.pattern object.id.pattern object.owner_subject.pattern source_ip.address"
for app in tapas other; do
  [ "$(cfg ".service.pipelines.\"logs/${app}\"" | jq -cS .)" = "{\"exporters\":[\"routing/${app}\"],\"processors\":[\"transform/${app}\"],\"receivers\":[\"otlp/${app}\"]}" ] \
    || fail "source ${app}: its receiver must feed only its own pipeline logs/${app}"
  [ "$(cfg ".processors.\"transform/${app}\".log_statements[] | select(.context == \"resource\") | .statements")" \
    = "[\"keep_keys(resource.attributes, [])\",\"set(resource.attributes[\\\"app\\\"], \\\"${app}\\\")\"]" ] \
    || fail "source ${app}: its pipeline must set app to the constant \"${app}\" and keep no resource attribute of the sender's"
  # No count a sender chose reaches the store: Loki keeps a non-zero dropped
  # attribute count of the record or the scope as structured metadata.
  [ "$(cfg "[.processors.\"transform/${app}\".log_statements[] | select(.context == \"log\") | .statements[] | select(. == \"set(log.dropped_attributes_count, 0)\")] | length")" = "1" ] \
    || fail "source ${app}: its transform must set log.dropped_attributes_count to 0"
  [ "$(cfg "[.processors.\"transform/${app}\".log_statements[] | select(.context == \"scope\") | .statements[] | select(. == \"set(scope.dropped_attributes_count, 0)\")] | length")" = "1" ] \
    || fail "source ${app}: its transform must set scope.dropped_attributes_count to 0"
  [ "$(cfg ".processors.\"transform/${app}\".error_mode")" = '"propagate"' ] \
    || fail "source ${app}: its transform must fail the request on an error, not pass the record on"
  # The rules, in the format's order, each to a reject pipeline named for the
  # app and the rule; what passes goes to the audit Loki.
  [ "$(cfg ".connectors.\"routing/${app}\".table | map(.pipelines | join(\",\")) | join(\" \")")" \
    = "\"$(for r in $v1_rules; do printf 'logs/%s.%s ' "$app" "$r"; done | sed 's/ $//')\"" ] \
    || fail "source ${app}: its rules must route, in the format's order, to logs/${app}.<rule>"
  [ "$(cfg ".connectors.\"routing/${app}\" | [.error_mode, (.default_pipelines | join(\",\"))] | join(\" \")")" = "\"propagate logs/${app}.store\"" ] \
    || fail "source ${app}: what passes every rule must go to logs/${app}.store, and an error must not route a record there"
  [ "$(cfg ".service.pipelines.\"logs/${app}.store\"" | jq -cS .)" = "{\"exporters\":[\"otlp_http/audit-loki\"],\"processors\":[\"transform/body\"],\"receivers\":[\"routing/${app}\"]}" ] \
    || fail "source ${app}: logs/${app}.store must write the body and send to the audit Loki"
  for r in $v1_rules; do
    [ "$(cfg ".service.pipelines.\"logs/${app}.${r}\"" | jq -cS .)" = "{\"exporters\":[\"debug/${app}.${r}\"],\"receivers\":[\"routing/${app}\"]}" ] \
      || fail "source ${app}: the rejects of ${r} must go only to debug/${app}.${r}"
    [ "$(cfg ".exporters.\"debug/${app}.${r}\".verbosity")" = '"basic"' ] \
      || fail "source ${app}: debug/${app}.${r} must log at basic verbosity, which prints no field value"
  done
done
# The rules are written once: every source's table is the same but for its name.
[ "$(cfg '.connectors."routing/tapas".table' | sed 's/tapas\./APP./g')" = "$(cfg '.connectors."routing/other".table' | sed 's/other\./APP./g')" ] \
  || fail "every v1 source must get the same rules"
[ "$(cfg '[.service.pipelines | keys[] | select(test("^logs/"))] | length')" = "$(( 2 * (2 + $(wc -w <<<"$v1_rules")) ))" ] \
  || fail "the collector must have only the sources' pipelines"

# The sender's answer is the audit Loki's: no batch, no queue, no retry (F2).
[ "$(cfg '[.processors | keys[] | select(test("^batch"))] | length')" = "0" ] || fail "the audit collector must not batch"
[ "$(cfg '[.exporters[] | .sending_queue.enabled] | unique')" = "[false]" ] \
  || fail "every audit collector exporter must turn its sending queue off"
[ "$(cfg '.exporters."otlp_http/audit-loki" | [.logs_endpoint, .retry_on_failure.enabled, .sending_queue.enabled]')" \
  = '["http://test-audit-loki.default.svc.cluster.local:3100/otlp/v1/logs",false,false]' ] \
  || fail "the audit collector must send to the audit Loki's OTLP path with no queue and no retry"

# A Service port and a policy rule per source, and nothing else open to it.
[ "$(yq -o json -I0 'select(.kind == "Service" and .metadata.name == "test-audit-collector") | .spec.ports' <<<"$SRC_OUT")" \
  = '[{"name":"otlp-4318","port":4318,"targetPort":4318,"protocol":"TCP"},{"name":"otlp-4319","port":4319,"targetPort":4319,"protocol":"TCP"}]' ] \
  || fail "the audit collector's Service must have one port per source"
collector_np='select(.kind == "NetworkPolicy" and .metadata.name == "test-audit-collector")'
[ "$(yq -o json -I0 "$collector_np | .spec.podSelector.matchLabels" <<<"$SRC_OUT" | jq -cS .)" \
  = '{"app.kubernetes.io/instance":"test","app.kubernetes.io/name":"audit-collector"}' ] \
  || fail "the audit collector's NetworkPolicy must select its pods"
[ "$(yq -N "$collector_np | .spec.policyTypes | join(\",\")" <<<"$SRC_OUT")" = "Ingress" ] \
  || fail "the audit collector's NetworkPolicy must restrict ingress"
[ "$(yq -o json -I0 "$collector_np | .spec.ingress" <<<"$SRC_OUT" | jq -cS .)" \
  = '[{"from":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"tapas"}}}],"ports":[{"port":4318,"protocol":"TCP"}]},{"from":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"other-ns"}}}],"ports":[{"port":4319,"protocol":"TCP"}]},{"from":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"monitoring"}},"podSelector":{"matchLabels":{"app.kubernetes.io/instance":"opentelemetry-collector","app.kubernetes.io/name":"opentelemetry-collector","component":"agent-collector"}}}],"ports":[{"port":8888,"protocol":"TCP"}]}]' ] \
  || fail "the audit collector's NetworkPolicy must admit each source's namespace to its port only, and NIC's collector to the metrics port 8888 only"

# Its own metrics (reject counts, failed sends) reach Mimir: NIC's collector
# scrapes pods annotated prometheus.io/scrape, on the port they name.
[ "$(jq -c '.metadata.annotations | {"prometheus.io/scrape", "prometheus.io/port"}' <<<"$collector_pod")" \
  = '{"prometheus.io/scrape":"true","prometheus.io/port":"8888"}' ] \
  || fail "the audit collector's pods must be annotated for scraping on 8888, got $(jq -c '.metadata.annotations' <<<"$collector_pod")"
[ "$(jq -r '.spec.containers[0].ports[] | select(.name == "metrics") | .containerPort' <<<"$collector_pod")" = "8888" ] \
  || fail "the annotated port must be the collector's metrics port"
[ "$(cfg '.service.telemetry.metrics.readers[0].pull.exporter.prometheus | [.host, .port]')" = '["0.0.0.0",8888]' ] \
  || fail "the collector must serve its metrics on 0.0.0.0:8888, the port its pods are annotated with"
# The scraper follows the namespace NIC's collector runs in, and audit.collector.metricsScraper.
SCRAPE_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set audit.enabled=true \
  --set-json "audit.sources=[{\"namespace\":\"tapas\",\"app\":\"tapas\",\"format\":\"v1\",\"port\":4318}]" \
  --set otelCollectorOverrides.namespace=obs)"
[ "$(yq -o json -I0 "$collector_np | .spec.ingress[-1].from[0].namespaceSelector" <<<"$SCRAPE_OUT" | jq -cS .)" \
  = '{"matchLabels":{"kubernetes.io/metadata.name":"obs"}}' ] \
  || fail "the metrics scraper's namespace must follow otelCollectorOverrides.namespace"
SCRAPE_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set audit.enabled=true \
  --set-json "audit.sources=[{\"namespace\":\"tapas\",\"app\":\"tapas\",\"format\":\"v1\",\"port\":4318}]" \
  --set-json 'audit.collector.metricsScraper={"namespaceSelector":null,"podSelector":{"matchLabels":{"app.kubernetes.io/name":null,"app.kubernetes.io/instance":null,"component":null,"app":"scraper"}}}')"
[ "$(yq -o json -I0 "$collector_np | .spec.ingress[-1]" <<<"$SCRAPE_OUT" | jq -cS .)" \
  = '{"from":[{"podSelector":{"matchLabels":{"app":"scraper"}}}],"ports":[{"port":8888,"protocol":"TCP"}]}' ] \
  || fail "the metrics scraper must follow audit.collector.metricsScraper"
assert_render_fails "audit.sources without audit.collector.metricsScraper must be refused" \
  'audit.collector.metricsScraper must not be empty' \
  --set audit.enabled=true --set-json "audit.sources=[{\"namespace\":\"tapas\",\"app\":\"tapas\",\"format\":\"v1\",\"port\":4318}]" \
  --set-json 'audit.collector.metricsScraper=null'

# It reads no pod logs with only v1 sources: no host path, no log mount (F8).
[ "$(jq -c '[.spec.volumes[] | keys[] | select(. != "name")] | unique' <<<"$collector_pod")" = '["configMap"]' ] \
  || fail "with only v1 sources the audit collector must mount only its config, got $(jq -c '.spec.volumes' <<<"$collector_pod")"
jq -e '[.spec.containers[], .spec.initContainers[]] | .[].volumeMounts[]? | select(.mountPath | test("^/var/log"))' <<<"$collector_pod" >/dev/null \
  && fail "with only v1 sources the audit collector must not mount pod logs"

# It waits before it listens, so its NetworkPolicy applies first (Q78).
first_init="$(jq -r '.spec.initContainers[0] | .name + " " + (.command | join(" "))' <<<"$collector_pod")"
grep -q '^wait-for-network-policy sleep [0-9][0-9]*$' <<<"$first_init" \
  || fail "the audit collector must wait in an init container before it listens, got [${first_init}]"

# Non-root, with a read-only root, in every container.
[ "$(jq '.spec.securityContext.runAsNonRoot' <<<"$collector_pod")" = "true" ] \
  || fail "the audit collector's pod must run as non-root"
weak="$(jq -r '[.spec.containers[], .spec.initContainers[]] | .[] | select(.securityContext.readOnlyRootFilesystem != true or .securityContext.allowPrivilegeEscalation != false or (.securityContext.capabilities.drop | index("ALL")) == null) | .name' <<<"$collector_pod")"
[ -z "$weak" ] || fail "every audit collector container must have a read-only root, no privilege escalation and no capabilities, not: ${weak//$'\n'/, }"

# It needs nothing from the Kubernetes API: no role, and no token in its pods.
collector_sa="$(jq -r '.spec.serviceAccountName // ""' <<<"$collector_pod")"
[ "$collector_sa" = "test-audit-collector" ] || fail "the audit collector must run as its own ServiceAccount, got [${collector_sa}]"
[ "$(jq '.spec.automountServiceAccountToken' <<<"$collector_pod")" = "false" ] \
  || fail "the audit collector's pods must not mount a ServiceAccount token"
bound="$(yq -N 'select(.kind == "ClusterRoleBinding" or .kind == "RoleBinding") | select(.subjects[]?.name == "test-audit-collector") | .metadata.name' <<<"$SRC_OUT")"
[ -z "$bound" ] || fail "the audit collector must have no role, got: ${bound//$'\n'/, }"
readers="$(secret_readers SRC_OUT)$(indirect_readers SRC_OUT)"
[ -z "$readers" ] || fail "SRC_OUT: no role may grant access to Secrets or a way around its permissions, got: ${readers//$'\n'/, }"

# With sources, the rest of the render is still byte for byte what it is with audit off.
SRC_SAME_ON="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set grafana.adminPassword=fixed-for-diff \
  --set audit.enabled=true --set-json "audit.sources=${SOURCES}")"
diff <(docs_except SRC_SAME_ON "$AUDIT_SOURCES") <(docs_except SAME_OFF '^$') >/dev/null \
  || fail "audit.sources must leave every object outside the audit ones byte for byte the same"
dupes="$(yq -N '.kind + "/" + (.metadata.namespace // "") + "/" + .metadata.name' <<<"$SRC_OUT" | sort | uniq -d)"
[ -z "$dupes" ] || fail "with audit.sources no two objects may share kind, namespace and name: ${dupes//$'\n'/, }"

# What audit.sources refuses (F5).
src() { printf '{"namespace":"%s","app":"%s","format":"%s","port":%s}' "$@"; }
assert_render_fails "two sources on one port must be refused" \
  'audit.sources: port 4318 is used by both "tapas" and "other"' \
  --set audit.enabled=true --set-json "audit.sources=[$(src tapas tapas v1 4318),$(src other-ns other v1 4318)]"
assert_render_fails "a repeated app must be refused" \
  'audit.sources: app "tapas" is listed twice' \
  --set audit.enabled=true --set-json "audit.sources=[$(src tapas tapas v1 4318),$(src other-ns tapas v1 4319)]"
for bad in Tapas a_b -tapas tapas- '' "$(printf 'a%.0s' {1..64})"; do
  assert_render_fails "app \"${bad}\" must be refused" \
    'audit.sources: app .* is not a DNS label' \
    --set audit.enabled=true --set-json "audit.sources=[$(src tapas "$bad" v1 4318)]"
  assert_render_fails "namespace \"${bad}\" must be refused" \
    'audit.sources: namespace .* of app "tapas" is not a DNS label' \
    --set audit.enabled=true --set-json "audit.sources=[$(src "$bad" tapas v1 4318)]"
done
for format in keycloak v2 ''; do
  assert_render_fails "format \"${format}\" must be refused in this version" \
    "audit.sources: format \"${format}\" of app \"tapas\" is not supported yet" \
    --set audit.enabled=true --set-json "audit.sources=[$(src tapas tapas "$format" 4318)]"
done
# Values reused from a release without audit.collector would give it no image and
# no wait before it listens: refused, and told what to do.
NO_COLLECTOR_CHART="$(mktemp -d)"
cp -r "$CHART" "$NO_COLLECTOR_CHART/chart"
yq -i 'del(.audit.collector)' "$NO_COLLECTOR_CHART/chart/values.yaml"
if out="$(helm template test "$NO_COLLECTOR_CHART/chart" --set nebariapp.enabled=false --set audit.enabled=true \
  --set-json "audit.sources=[$(src tapas tapas v1 4318)]" 2>&1)"; then
  rm -rf "$NO_COLLECTOR_CHART"; fail "audit.sources without audit.collector's values must be refused"
fi
rm -rf "$NO_COLLECTOR_CHART"
grep -q 'audit.collector has no values.*reset-then-reuse-values' <<<"$out" \
  || fail "the refusal without audit.collector must say what to do (failed for another reason: ${out})"
# audit.sources must be a list: a map would also range.
assert_render_fails "audit.sources as a map must be refused" \
  'audit.sources must be a list' \
  --set audit.enabled=true --set-json "audit.sources={\"a\":$(src tapas tapas v1 4318)}"
# Both waits are required (Q78): an empty list would let a pod listen before its policy applies.
assert_render_fails "an empty audit.collector.initContainers must be refused" \
  'audit.collector.initContainers must not be empty' \
  --set audit.enabled=true --set-json "audit.sources=[$(src tapas tapas v1 4318)]" --set-json 'audit.collector.initContainers=[]'
assert_render_fails "an empty lokiAudit.singleBinary.initContainers must be refused" \
  'lokiAudit.singleBinary.initContainers must not be empty' \
  --set audit.enabled=true --set-json 'lokiAudit.singleBinary.initContainers=[]'
for port in 0 80 1023 65536 8888 13133 4318.5 '"4318"' null; do
  assert_render_fails "port ${port} must be refused" \
    'audit.sources: port .* of app "tapas" must be' \
    --set audit.enabled=true --set-json "audit.sources=[$(src tapas tapas v1 "$port")]"
done

# --- The audit route (audit.route) ---
# The only way to read the audit Loki from outside: one path, one method, on a
# hostname of its own, with a token from the issuer, for the audience, that
# names one of the auditor groups (Q42, 2F4). Shapes from Envoy Gateway v1.9.1.
route_kinds='select(.kind == "HTTPRoute" or .kind == "SecurityPolicy")'

# No hostname (the default) renders no route, with audit off or on.
for mode_out in DEFAULT_OUT AUDIT_OUT SRC_OUT; do
  [ -z "$(yq -N "$route_kinds | .metadata.name" <<<"${!mode_out}")" ] \
    || fail "${mode_out}: with no audit.route.hostname no audit route may render"
done

ROUTE_ARGS=(--set audit.enabled=true --set audit.route.hostname=audit.example.test
  --set audit.route.issuer=https://keycloak.example.test/realms/nebari)
ROUTE_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false "${ROUTE_ARGS[@]}")"
[ "$(yq -N "$route_kinds | .kind + \"/\" + .metadata.namespace + \"/\" + .metadata.name" <<<"$ROUTE_OUT" | sort | xargs)" \
  = "HTTPRoute/default/test-audit-loki SecurityPolicy/default/test-audit-loki" ] \
  || fail "audit.route.hostname must render one HTTPRoute and one SecurityPolicy, test-audit-loki, in the audit Loki's namespace"
[ "$(docs_from ROUTE_OUT '^nebari-lgtm-pack/templates/audit/route.yaml$' | jq -r '.kind' | sort | xargs)" = "HTTPRoute SecurityPolicy" ] \
  || fail "the audit route must come from templates/audit/route.yaml"
http_route="$(yq -o json -I0 'select(.kind == "HTTPRoute" and .metadata.name == "test-audit-loki")' <<<"$ROUTE_OUT")"
policy="$(yq -o json -I0 'select(.kind == "SecurityPolicy" and .metadata.name == "test-audit-loki")' <<<"$ROUTE_OUT")"
# route_is <json> <jq path> <expected compact JSON> <message>
route_is() {
  local got; got="$(jq -cS "$2" <<<"$1")"
  [ "$got" = "$(jq -cS . <<<"$3")" ] || fail "$4, got ${got}"
}
route_is "$http_route" '.apiVersion' '"gateway.networking.k8s.io/v1"' "the audit route must be a Gateway API v1 HTTPRoute"
route_is "$policy" '.apiVersion' '"gateway.envoyproxy.io/v1alpha1"' "the audit route's check must be an Envoy Gateway SecurityPolicy"
route_is "$http_route" '.spec.hostnames' '["audit.example.test"]' "the audit route must answer only on audit.route.hostname"
route_is "$http_route" '.spec.parentRefs' '[{"name":"nebari-gateway","namespace":"envoy-gateway-system","sectionName":"https"}]' \
  "the audit route must attach to Nebari's gateway's https listener by default"
# Exactly one rule: GET on the exact query_range path. Anything else has no route: 404.
route_is "$http_route" '.spec.rules | length' '1' "the audit route must have exactly one rule"
route_is "$http_route" '.spec.rules[0].matches' '[{"path":{"type":"Exact","value":"/loki/api/v1/query_range"},"method":"GET"}]' \
  "the audit route must match only GET /loki/api/v1/query_range, exactly"
route_is "$http_route" '.spec.rules[0].timeouts' '{"request":"30s"}' "the audit route must have an explicit 30s request timeout"
route_is "$http_route" '.spec.rules[0] | keys' '["backendRefs","matches","timeouts"]' \
  "the audit route's rule must not rewrite, redirect or add filters"
# Its backend is the audit Loki's own Service and HTTP port.
route_is "$http_route" '.spec.rules[0].backendRefs' '[{"name":"test-audit-loki","port":3100}]' \
  "the audit route must forward to the audit Loki's Service on its HTTP port"
[ "$(yq -N 'select(.kind == "Service" and .metadata.name == "test-audit-loki") | .metadata.namespace + " " + (.spec.ports[] | select(.name == "http-metrics") | .port | tostring)' <<<"$ROUTE_OUT")" = "default 3100" ] \
  || fail "the audit route's backend must be a Service the audit Loki renders, with port 3100"
# The check: a JWT from the issuer, for the audience, and one of the groups.
route_is "$policy" '.spec.targetRefs' '[{"group":"gateway.networking.k8s.io","kind":"HTTPRoute","name":"test-audit-loki"}]' \
  "the audit route's SecurityPolicy must target exactly the audit route"
route_is "$policy" '.spec | keys' '["authorization","jwt","targetRefs"]' \
  "the audit route's SecurityPolicy must hold only the JWT check and the authorization"
route_is "$policy" '.spec.jwt' '{"providers":[{"name":"audit","issuer":"https://keycloak.example.test/realms/nebari","audiences":["audit"],"remoteJWKS":{"uri":"https://keycloak.example.test/realms/nebari/protocol/openid-connect/certs"}}]}' \
  "the audit route must require a JWT from audit.route.issuer for the audience audit, keys from the issuer's JWKS, never optional"
route_is "$policy" '.spec.authorization' '{"defaultAction":"Deny","rules":[{"name":"auditors","action":"Allow","principal":{"jwt":{"provider":"audit","claims":[{"name":"groups","valueType":"StringArray","values":["/auditors"]}]}}}]}' \
  "the audit route must deny by default and allow only a groups claim that holds the full group path /auditors"

# Every setting follows its value.
OVR_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false "${ROUTE_ARGS[@]}" \
  --set audit.route.audience=audit-read --set-json 'audit.route.groups=["/org/auditors"]' --set audit.route.timeout=45s \
  --set audit.route.jwksURI=https://keys.example.test/jwks.json \
  --set-json 'audit.route.parentRef={"name":"gw","namespace":"gw-ns","sectionName":"audit"}')"
ovr_route="$(yq -o json -I0 'select(.kind == "HTTPRoute")' <<<"$OVR_OUT")"
ovr_policy="$(yq -o json -I0 'select(.kind == "SecurityPolicy")' <<<"$OVR_OUT")"
route_is "$ovr_route" '.spec.parentRefs' '[{"name":"gw","namespace":"gw-ns","sectionName":"audit"}]' "audit.route.parentRef must set the route's parent"
route_is "$ovr_route" '.spec.rules[0].timeouts.request' '"45s"' "audit.route.timeout must set the route's request timeout"
route_is "$ovr_policy" '.spec.jwt.providers[0].audiences' '["audit-read"]' "audit.route.audience must set the required audience"
route_is "$ovr_policy" '.spec.jwt.providers[0].remoteJWKS.uri' '"https://keys.example.test/jwks.json"' "audit.route.jwksURI must replace the issuer's JWKS address"
route_is "$ovr_policy" '.spec.authorization.rules[0].principal.jwt.claims[0].values' '["/org/auditors"]' "audit.route.groups must set the allowed groups"
# Keycloak's iss has no trailing slash, and Envoy compares the issuer exactly:
# an issuer written with one would give every auditor a 401.
assert_render_fails "an audit.route.issuer with a trailing slash must be refused" \
  'audit.route.issuer must not end with "/"' "${ROUTE_ARGS[@]}" \
  --set audit.route.issuer=https://keycloak.example.test/realms/nebari/

# A route without its check can never render (2F4).
assert_render_fails "an empty audit.route.hostname must be refused" \
  'audit.route.hostname must not be empty' --set audit.enabled=true --set audit.route.hostname= \
  --set audit.route.issuer=https://keycloak.example.test/realms/nebari
assert_render_fails "audit.route.issuer without a hostname must be refused" \
  'audit.route.hostname must not be empty' --set audit.enabled=true --set audit.route.issuer=https://keycloak.example.test/realms/nebari
assert_render_fails "an audit route with no issuer must be refused" \
  'audit.route.issuer must not be empty' --set audit.enabled=true --set audit.route.hostname=audit.example.test
assert_render_fails "an empty audit.route.issuer must be refused" \
  'audit.route.issuer must not be empty' "${ROUTE_ARGS[@]}" --set audit.route.issuer=
assert_render_fails "an empty audit.route.groups must be refused" \
  'audit.route.groups must be a list of one or more group names' "${ROUTE_ARGS[@]}" --set-json 'audit.route.groups=[]'
assert_render_fails "audit.route.groups as null must be refused" \
  'audit.route.groups must be a list of one or more group names' "${ROUTE_ARGS[@]}" --set-json 'audit.route.groups=null'
assert_render_fails "audit.route.groups as a string must be refused" \
  'audit.route.groups must be a list of one or more group names' "${ROUTE_ARGS[@]}" --set audit.route.groups=auditors
assert_render_fails "an empty group name must be refused" \
  'audit.route.groups must be a list of one or more group names' "${ROUTE_ARGS[@]}" --set-json 'audit.route.groups=["auditors",""]'
# With no audience Envoy Gateway checks none, so any token from the issuer would do.
assert_render_fails "an empty audit.route.audience must be refused" \
  'audit.route.audience must not be empty' "${ROUTE_ARGS[@]}" --set audit.route.audience=
for timeout in '' 0 30 '30 s' 1d 0s 0ms 0h0m; do
  assert_render_fails "audit.route.timeout [${timeout}] must be refused" \
    'audit.route.timeout must be a Gateway API duration' "${ROUTE_ARGS[@]}" --set-string "audit.route.timeout=${timeout}"
done
# The signing keys come over https; http only with audit.route.allowInsecureIssuer.
assert_render_fails "an http audit.route.issuer must be refused" \
  'audit.route.issuer must be an https URL.*allowInsecureIssuer: true' "${ROUTE_ARGS[@]}" \
  --set audit.route.issuer=http://keycloak.example.test/realms/nebari
assert_render_fails "an http audit.route.jwksURI must be refused" \
  'audit.route.jwksURI must be an https URL.*allowInsecureIssuer: true' "${ROUTE_ARGS[@]}" \
  --set audit.route.jwksURI=http://keys.example.test/jwks.json
assert_render_fails "an audit.route.jwksURI that is not a URL must be refused" \
  'audit.route.jwksURI must be an https URL' "${ROUTE_ARGS[@]}" --set audit.route.jwksURI=keys
assert_render_fails "an audit.route.issuer that is not a URL must be refused, even with allowInsecureIssuer" \
  'audit.route.issuer must be an https URL' "${ROUTE_ARGS[@]}" --set audit.route.issuer=keycloak --set audit.route.allowInsecureIssuer=true
INSECURE_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false "${ROUTE_ARGS[@]}" \
  --set audit.route.issuer=http://keycloak.keycloak.svc:8080/realms/nebari --set audit.route.allowInsecureIssuer=true)"
route_is "$(yq -o json -I0 'select(.kind == "SecurityPolicy")' <<<"$INSECURE_OUT")" '.spec.jwt.providers[0] | [.issuer, .remoteJWKS.uri]' \
  '["http://keycloak.keycloak.svc:8080/realms/nebari","http://keycloak.keycloak.svc:8080/realms/nebari/protocol/openid-connect/certs"]' \
  "an http issuer must render with audit.route.allowInsecureIssuer: true"
# Values that cannot work get the chart's own message, not a later refusal.
for hostname in https://audit.example.test ' ' '*.example.test' Audit.Example.Test audit.example.test:443 audit.example.test/x; do
  assert_render_fails "audit.route.hostname [${hostname}] must be refused" \
    'audit.route.hostname must be one lowercase DNS name' "${ROUTE_ARGS[@]}" --set-string "audit.route.hostname=${hostname}"
done
assert_render_fails "a list as audit.route.audience must be refused" \
  'audit.route.audience must be one audience name' "${ROUTE_ARGS[@]}" --set-json 'audit.route.audience=["a","b"]'
assert_render_fails "a group name of only spaces must be refused" \
  'audit.route.groups must be a list of one or more group names' "${ROUTE_ARGS[@]}" --set-json 'audit.route.groups=[" "]'
# With audit off, the route's values render nothing.
OFF_ROUTE_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false \
  --set audit.route.hostname=audit.example.test --set audit.route.issuer=https://keycloak.example.test/realms/nebari)"
[ -z "$(yq -N "$route_kinds | .metadata.name" <<<"$OFF_ROUTE_OUT")" ] || fail "with audit.enabled=false the audit route must not render"

# With the route, everything outside the audit objects is still byte for byte the same.
ROUTE_SAME_ON="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set grafana.adminPassword=fixed-for-diff \
  "${ROUTE_ARGS[@]}" --set-json "audit.sources=${SOURCES}")"
diff <(docs_except ROUTE_SAME_ON "$AUDIT_SOURCES") <(docs_except SAME_OFF '^$') >/dev/null \
  || fail "audit.route must leave every object outside the audit ones byte for byte the same"
dupes="$(yq -N '.kind + "/" + (.metadata.namespace // "") + "/" + .metadata.name' <<<"$ROUTE_SAME_ON" | sort | uniq -d)"
[ -z "$dupes" ] || fail "with audit.route no two objects may share kind, namespace and name: ${dupes//$'\n'/, }"

# `helm upgrade --reuse-values` from 0.3.2 replaces this chart's defaults with
# the old release's, which have no audit or lokiAudit key. That must render
# nothing new and not fail (Helm leaves a dependency on when its condition key
# is missing).
REUSE_CHART="$(mktemp -d)"
trap 'rm -rf "$REUSE_CHART"' EXIT
cp -r "$CHART" "$REUSE_CHART/chart"
yq -i 'del(.audit) | del(.lokiAudit)' "$REUSE_CHART/chart/values.yaml"
REUSE_OUT="$(helm template test "$REUSE_CHART/chart" --namespace default --set nebariapp.enabled=false \
  --set grafana.adminPassword=fixed-for-diff 2>&1)" || fail "a render with 0.3.2's values must not fail: ${REUSE_OUT}"
diff <(yq -o json -I0 'select(.kind != null)' <<<"$REUSE_OUT") <(yq -o json -I0 'select(.kind != null)' <<<"$SAME_OFF") >/dev/null \
  || fail "a render with 0.3.2's values must render exactly what audit.enabled=false renders"

# Reused from a release with audit and no audit.route: no route, and no failure.
cp "$CHART/values.yaml" "$REUSE_CHART/chart/values.yaml"
yq -i 'del(.audit.route)' "$REUSE_CHART/chart/values.yaml"
NO_ROUTE_OUT="$(helm template test "$REUSE_CHART/chart" --namespace default --set nebariapp.enabled=false \
  --set audit.enabled=true 2>&1)" || fail "a render with audit values and no audit.route must not fail: ${NO_ROUTE_OUT}"
[ -z "$(yq -N "$route_kinds | .metadata.name" <<<"$NO_ROUTE_OUT")" ] || fail "audit values with no audit.route must render no route"

# --- The audit dashboard and alert rules (audit.enabled, journey 10) ---
# An operator sees in Grafana when audit events stop going out, are set aside,
# or are rejected. Both are ConfigMaps that render only with audit.enabled,
# read metrics from Mimir only, and give Grafana nothing of the audit Loki.
audit_dash='select(.kind == "ConfigMap" and .metadata.name == "test-nebari-lgtm-pack-audit-dashboard")'
audit_alerts='select(.kind == "ConfigMap" and .metadata.name == "test-nebari-lgtm-pack-audit-alerts")'

# Off: none of it. (Checked on the default render: Helm template output names no
# audit metric.)
assert_not_contains DEFAULT_OUT 'tapas_audit' "audit.enabled=false must render no audit metric"
[ -z "$(yq -N 'select(.kind == "ConfigMap" and .metadata.labels.grafana_alert != null) | .metadata.name' <<<"$DEFAULT_OUT")" ] \
  || fail "audit.enabled=false must render no alert rules"
assert_not_contains DEFAULT_OUT 'nebari-audit' "audit.enabled=false must render no audit dashboard"
assert_not_contains REUSE_OUT 'tapas_audit' "values without an audit key must render no audit metric"

# On: one dashboard and one rules ConfigMap, from the audit templates, in the
# namespace Grafana's sidecars watch, and not in the dashboards/ ConfigMap.
[ "$(yq -o json -I0 "$audit_dash" <<<"$AUDIT_OUT" | jq -c '[.metadata.namespace, .metadata.labels.grafana_dashboard, .metadata.annotations.grafana_folder]')" \
  = '["default","1","Nebari"]' ] \
  || fail "audit.enabled=true must render the audit dashboard as a ConfigMap labelled grafana_dashboard in the Nebari folder"
[ "$(yq -o json -I0 "$audit_alerts" <<<"$AUDIT_OUT" | jq -c '[.metadata.namespace, .metadata.labels.grafana_alert]')" = '["default","1"]' ] \
  || fail "audit.enabled=true must render the alert rules as a ConfigMap labelled grafana_alert"
[ -n "$(docs_from AUDIT_OUT '^nebari-lgtm-pack/templates/audit/grafana' | jq -r 'select(.metadata.name == "test-nebari-lgtm-pack-audit-dashboard") | .metadata.name')" ] \
  || fail "the audit dashboard must come from templates/audit/"
[ -z "$(yq -N 'select(.kind == "ConfigMap" and .metadata.name == "test-nebari-lgtm-pack-dashboards") | .data | keys | .[] | select(test("audit"))' <<<"$AUDIT_OUT")" ] \
  || fail "the audit dashboard must not be in the dashboards/ ConfigMap, which renders whatever audit.enabled says"

dash_json="$(yq -o json -I0 "$audit_dash" <<<"$AUDIT_OUT" | jq -r '.data."nebari-audit.json"')"
jq -e . <<<"$dash_json" >/dev/null || fail "the audit dashboard must be valid JSON"
[ "$(jq -r '.uid' <<<"$dash_json")" = "nebari-audit" ] || fail "the audit dashboard's uid must be nebari-audit"
# Mimir only: no Loki data source anywhere in it, the audit Loki's least of all.
[ "$(jq -c '[.. | objects | select(has("datasource")) | .datasource | if type == "object" then .uid else . end] | unique' <<<"$dash_json")" = '["mimir"]' ] \
  || fail "every panel and query of the audit dashboard must use the Mimir data source, got $(jq -c '[.. | objects | .datasource? // empty] | unique' <<<"$dash_json")"
jq -e '[.. | objects | select((.type? // "" | tostring | test("loki"; "i")) or (.uid? // "" | tostring | test("loki"; "i")))] | length == 0' <<<"$dash_json" >/dev/null \
  || fail "the audit dashboard must have no Loki data source, by type or uid"
# The six panels, each with a query.
[ "$(jq -c '[.panels[] | .title]' <<<"$dash_json")" \
  = '["Rows waiting","Age of the oldest waiting","Failed sends","Set aside","Refused reads","Rejects by app and rule"]' ] \
  || fail "the audit dashboard must have the six panels, got $(jq -c '[.panels[] | .title]' <<<"$dash_json")"
jq -e 'all(.panels[]; (.targets | length) > 0 and all(.targets[]; (.expr | length) > 0))' <<<"$dash_json" >/dev/null \
  || fail "every audit panel must have a query"
# Metric names as Mimir stores what reaches it over OTLP (no unit or _total
# suffix, dots to underscores), and only those.
stored_metrics="otelcol_exporter_send_failed_log_records otelcol_exporter_sent_log_records otelcol_process_uptime tapas_audit_export_failures tapas_audit_export_oldest_age tapas_audit_export_pending tapas_audit_export_set_aside tapas_audit_read_refusals"
used="$(jq -r '.panels[].targets[].expr' <<<"$dash_json" | grep -oE '\b(tapas_audit|otelcol)_[a-z_]+' | sort -u | xargs)"
[ "$used" = "$stored_metrics" ] || fail "the audit dashboard must query exactly the stored metrics [${stored_metrics}], got [${used}]"
# The collector's series in the dashboard are the audit collector's only. NIC's
# collector adds the pod's namespace (service.namespace), so Mimir stores the
# job as <namespace>/<service.name>; without that it is the bare service.name.
[ -z "$(jq -r '.panels[].targets[].expr' <<<"$dash_json" | grep -oE 'otelcol_[a-z_]+\{[^}]*\}' | grep -vF 'job=~"(.+/)?nebari-audit-collector"')" ] \
  || fail "every otelcol_* selector in the audit dashboard must match the job nebari-audit-collector, with or without a namespace before it"
# Its counters: a new series counts whole only if the collector's metrics had
# no gap or it is young, so old counts do not show again after a gap.
uptime_x='otelcol_process_uptime{job=~"(.+/)?nebari-audit-collector"}'
jq -e --arg g " and on (job, instance) (${uptime_x} offset \$__rate_interval or ${uptime_x} < \$__rate_interval_ms / 1000 + 300)) or increase(" \
  '[.panels[].targets[].expr | select(contains("otelcol_"))] | length == 2 and all(.[]; contains($g))' <<<"$dash_json" >/dev/null \
  || fail "the audit dashboard's otelcol_* counters must count a new series whole only when the collector's uptime was there a window ago or is young"

rules="$(yq -o json -I0 "$audit_alerts" <<<"$AUDIT_OUT" | jq -r '.data."nebari-audit.yaml" // ""')"
[ -n "$rules" ] || fail "the alert rules must be in nebari-audit.yaml"
rules_json="$(yq -o json -I0 . <<<"$rules")"
rule() { jq -c ".groups[].rules[] | select(.uid == \"$1\") | $2" <<<"$rules_json"; }
[ "$(jq -c '[.apiVersion, (.groups | length), .groups[0].folder, .groups[0].interval, (.groups[0].rules | map(.uid))]' <<<"$rules_json")" \
  = '[1,1,"Nebari","1m",["nebari-audit-oldest-waiting","nebari-audit-set-aside","nebari-audit-rejects"]]' ] \
  || fail "the alert rules must be one group of three in the Nebari folder, evaluated every minute"
# threshold <uid>: the query, the comparison and the threshold the rule fires on.
threshold() {
  rule "$1" '[(.data[] | select(.refId == "A") | .datasourceUid, .model.expr), (.data[] | select(.datasourceUid == "__expr__") | .model.type, .model.expression, .model.conditions[0].evaluator.type, .model.conditions[0].evaluator.params[0]), .condition, .for]'
}
[ "$(threshold nebari-audit-oldest-waiting)" = '["mimir","max(tapas_audit_export_oldest_age)","threshold","A","gt",180,"C","5m"]' ] \
  || fail "the oldest-waiting rule must fire when the oldest event has waited over 180 s for 5 minutes (journey 10: 10 minutes with the 60 s export and 1m evaluation), got $(threshold nebari-audit-oldest-waiting)"
[ "$(threshold nebari-audit-set-aside)" = '["mimir","max(tapas_audit_export_set_aside)","threshold","A","gt",0,"C","0s"]' ] \
  || fail "the set-aside rule must fire as soon as an event is set aside, got $(threshold nebari-audit-set-aside)"
# Rejects: only the audit collector's debug/<app>.<rule> exporters (its
# series carry job="<namespace>/nebari-audit-collector"), a series new in the window
# counted whole (but not one that is back after a gap in the collector's
# metrics), by app and rule.
rejects_x='otelcol_exporter_sent_log_records{job=~"(.+/)?nebari-audit-collector",exporter=~"debug/.+"}'
rejects_expr="sum by (app, rule) (label_replace(label_replace(sum by (exporter) ( (${rejects_x} unless ${rejects_x} offset 5m and on (job, instance) (${uptime_x} offset 5m or ${uptime_x} < 600)) or increase(${rejects_x}[5m])), \"app\", \"\$1\", \"exporter\", \"debug/([^.]+)\\\\..+\"), \"rule\", \"\$1\", \"exporter\", \"debug/[^.]+\\\\.(.+)\"))"
reject_rule="$(threshold nebari-audit-rejects)"
[ "$reject_rule" = "$(jq -cn --arg e "$rejects_expr" '["mimir",$e,"threshold","A","gt",0,"C","0s"]')" ] \
  || fail "the rejects rule must fire on any reject the audit collector's debug exporters counted, got ${reject_rule}"
for uid in nebari-audit-oldest-waiting nebari-audit-set-aside nebari-audit-rejects; do
  [ "$(rule "$uid" '[.noDataState, .execErrState]')" = '["OK","Error"]' ] \
    || fail "${uid}: no data (no Tapas, or nothing rejected yet) must be OK, and a failed query an error"
  [ "$(rule "$uid" '.annotations.description | length > 0')" = "true" ] || fail "${uid}: must say what to do"
done
# Each says what to run.
for uid in nebari-audit-oldest-waiting nebari-audit-set-aside; do
  grep -q 'javo audit set-aside list' <<<"$(rule "$uid" '.annotations.description')" \
    || fail "${uid}: must say to run javo audit set-aside list"
done
grep -q 'kubectl logs -n default -l app.kubernetes.io/instance=test,app.kubernetes.io/name=audit-collector -c collector' <<<"$(rule nebari-audit-rejects '.annotations.description')" \
  || fail "nebari-audit-rejects: must say how to read the collector's record of the reject"
used="$(jq -r '.groups[].rules[].data[].model.expr // ""' <<<"$rules_json" | grep -oE '\b(tapas_audit|otelcol)_[a-z_]+' | sort -u)"
[ -z "$(comm -23 <(echo "$used") <(tr ' ' '\n' <<<"$stored_metrics"))" ] \
  || fail "the alert rules must query only the stored metrics, got: ${used//$'\n'/, }"

# A dead path is not silent (review Important 1). With a source listed, two
# more rules fire when what the others read stops arriving: Tapas's export
# gauges, and the audit collector's own series (always there while it runs,
# unlike its counters, which appear at their first count). Without a source
# nothing sends either, so neither renders.
[ "$(rule nebari-audit-tapas-metrics-missing '.uid')" = "" ] \
  || fail "with no audit.sources the Tapas metrics absence rule must not render"
[ "$(cfg '.service.telemetry.resource."service.name"')" = '"nebari-audit-collector"' ] \
  || fail "the audit collector's own metrics must carry service.name nebari-audit-collector, which Mimir stores in job"
src_rules_json="$(yq -o json -I0 "$audit_alerts" <<<"$SRC_OUT" | jq -r '.data."nebari-audit.yaml" // ""' | yq -o json -I0 .)"
src_rule() { jq -c ".groups[].rules[] | select(.uid == \"$1\") | $2" <<<"$src_rules_json"; }
[ "$(jq -c '[.groups[].rules[].uid]' <<<"$src_rules_json")" \
  = '["nebari-audit-oldest-waiting","nebari-audit-set-aside","nebari-audit-rejects","nebari-audit-tapas-metrics-missing","nebari-audit-collector-metrics-missing"]' ] \
  || fail "with audit.sources the alert rules must add the two absence rules, got $(jq -c '[.groups[].rules[].uid]' <<<"$src_rules_json")"
absence() {
  src_rule "$1" '[(.data[] | select(.refId == "A") | .datasourceUid, .model.expr), (.data[] | select(.datasourceUid == "__expr__") | .model.type, .model.expression, .model.conditions[0].evaluator.type, .model.conditions[0].evaluator.params[0]), .condition, .for, .noDataState, .execErrState]'
}
# absent_over_time over 5m, then 1m pending: fires within 7 minutes of the last sample.
[ "$(absence nebari-audit-tapas-metrics-missing)" = '["mimir","absent_over_time(tapas_audit_export_oldest_age[5m])","threshold","A","gt",0,"C","1m","OK","Error"]' ] \
  || fail "the Tapas metrics absence rule must fire when tapas_audit_export_oldest_age has had no sample for 5 minutes, got $(absence nebari-audit-tapas-metrics-missing)"
[ "$(absence nebari-audit-collector-metrics-missing)" = '["mimir","absent_over_time(otelcol_process_uptime{job=~\"(.+/)?nebari-audit-collector\"}[5m])","threshold","A","gt",0,"C","1m","OK","Error"]' ] \
  || fail "the collector metrics absence rule must fire when the audit collector's series have had no sample for 5 minutes, got $(absence nebari-audit-collector-metrics-missing)"
grep -q 'OTEL_' <<<"$(src_rule nebari-audit-tapas-metrics-missing '.annotations.description')" \
  || fail "the Tapas metrics absence rule must say to check that Tapas runs and exports its metrics (OTEL_* settings)"
grep -q 'audit.collector.metricsScraper' <<<"$(src_rule nebari-audit-collector-metrics-missing '.annotations.description')" \
  || fail "the collector metrics absence rule must say to check audit.collector.metricsScraper"
# The three others are the same with and without sources.
[ "$(jq -c '[.groups[].rules[] | select(.uid | test("missing") | not)]' <<<"$src_rules_json")" = "$(jq -c '[.groups[].rules[]]' <<<"$rules_json")" ] \
  || fail "audit.sources must not change the other three rules"
# The Tapas absence rule only with a source whose app is tapas: a deployment
# that sends from other apps only, or has not listed Tapas yet, would get it
# forever. The collector absence rule comes with any source; none, with none.
uids_for() {
  helm template test "$CHART" --namespace default --set nebariapp.enabled=false --set audit.enabled=true "$@" \
    | yq -o json -I0 "$audit_alerts" | jq -r '.data."nebari-audit.yaml" // ""' | yq -o json -I0 . | jq -c '[.groups[].rules[].uid | select(test("missing"))]'
}
[ "$(uids_for --set-json 'audit.sources=[{"namespace":"other-ns","app":"other","format":"v1","port":4319}]')" = '["nebari-audit-collector-metrics-missing"]' ] \
  || fail "sources without app tapas must render the collector absence rule and not the Tapas one"
[ "$(uids_for --set-json 'audit.sources=[{"namespace":"other-ns","app":"other","format":"v1","port":4319},{"namespace":"tapas","app":"tapas","format":"v1","port":4318}]')" \
  = '["nebari-audit-tapas-metrics-missing","nebari-audit-collector-metrics-missing"]' ] \
  || fail "a source with app tapas, in any position, must render both absence rules"
[ "$(uids_for)" = '[]' ] || fail "with no audit.sources neither absence rule may render"

# Grafana loads the rules before it starts and signs in with nothing to do it:
# they still load after an admin changes the password in the UI.
grafana_pod="$(yq -o json -I0 'select(.kind == "Deployment" and .metadata.name == "test-grafana") | .spec.template.spec' <<<"$DEFAULT_OUT")"
alerts_init="$(jq -c '.initContainers[] | select(.name == "grafana-init-sc-alerts")' <<<"$grafana_pod")"
[ -n "$alerts_init" ] || fail "Grafana must load alert rules in the init container grafana-init-sc-alerts"
[ "$(jq -c '[.env[] | select(.name == "LABEL" or .name == "RESOURCE" or .name == "FOLDER" or .name == "METHOD") | .value]' <<<"$alerts_init")" \
  = '["LIST","grafana_alert","/etc/grafana/provisioning/alerting","configmap"]' ] \
  || fail "the alert rules init container must list ConfigMaps labelled grafana_alert into Grafana's alerting folder once, got $(jq -c '.env' <<<"$alerts_init")"
jq -e '[.env[] | select(.name | test("GRAFANA_API|RELOAD"))] | length == 0' <<<"$alerts_init" >/dev/null \
  || fail "the alert rules init container must not sign in to Grafana"
jq -e '.restartPolicy == null' <<<"$alerts_init" >/dev/null \
  || fail "the alert rules init container must run once, before Grafana starts"
[ -z "$(jq -r '.containers[] | select(.name | test("sc-alerts")) | .name' <<<"$grafana_pod")" ] \
  || fail "no alerts sidecar may run beside Grafana: it would reload with the admin password"
[ "$(jq -r '.containers[] | select(.name == "grafana") | .volumeMounts[] | select(.mountPath == "/etc/grafana/provisioning/alerting") | .name' <<<"$grafana_pod")" = "sc-alerts-volume" ] \
  || fail "Grafana must read the alerting folder the init container writes"

echo "== rendering with the development values =="
DEV_OUT="$(helm template test "$CHART" --values "$CHART/../dev/values.yaml")"
[ -n "$(secret_password DEV_OUT test-grafana-admin)" ] || fail "dev/values.yaml must render an admin password"

echo "== rendering with all Mimir disabled =="
NO_MIMIR_OUT="$(helm template test "$CHART" --namespace default --set nebariapp.enabled=false \
  --set mimir.enabled=false)"
assert_not_contains NO_MIMIR_OUT 'name: Mimir' \
  "with no Mimir enabled, the Grafana Mimir datasource must be omitted"

echo "All rendering assertions passed."
