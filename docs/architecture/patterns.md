# Confirmed patterns

The patterns this chart follows, confirmed against the chart. Reviews check changes against them. A change that breaks or extends a pattern updates its entry in the same PR.

### The collector override sets only exporters on NIC's pipelines
On NIC's three pipelines (`logs`, `traces`, `metrics`) lgtm-pack's override sets only `exporters`, so NIC's receivers and processors survive (issue #30); a render test enforces it for those three. Pipelines the override defines itself are not covered by the rule.

**Exception (0.3.x and 0.4.x only):** while `promtail.enabled` is not the bool `false`, the `logs` pipeline also sets `receivers: [otlp]`. Lists are replaced on merge, so this drops NIC's `filelog` receiver and Promtail and the collector never both ship container logs. Processors are never set. 0.5.0 removes Promtail and returns all three pipelines to exporters only. `chart/tests/assert-rendering.sh` enforces both forms.
**Confirmed:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)

### A subchart role that grants too much is replaced by a narrower one
A subchart role that grants too much is turned off and replaced by a narrower template in this chart, switched by `rbac.<component>.create`.
**Confirmed:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)

### Defaults that `--reuse-values` would drop are guarded in the template
A default that an upgrade with `--reuse-values` would drop is guarded in the template, so the safe behavior holds when the key is missing. A subchart `condition:` already treats a missing key as enabled.
**Confirmed:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)

### No rendered role grants a way to Secrets
No role the chart renders may grant Secrets, `nodes/proxy`, exec, token minting or a wildcard subresource; a render test enforces it.
**Confirmed:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)

### The chart acts on NIC's collector only from hook Jobs
The chart acts on NIC's collector DaemonSet only from Helm hook Jobs, each with its own ServiceAccount and a Role that names that one DaemonSet.
**Confirmed:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)

### The pack never writes NIC's collector config; what it adds beside NIC's collector is a separate object in the collector's namespace
`chart/templates/otel-collector-config-patch.yaml:1-34`, `chart/templates/otel-collector-config-patch.yaml:101-105`

The override is its own ConfigMap, `opentelemetry-collector-overrides`, which NIC's collector mounts as an optional extra config file; NIC's own ConfigMap is never patched (that approach lost the patch on every Argo CD sync, argoproj/argo-cd#7478). The one write to an object NIC owns is the post-install Job's `rollout restart` of the collector DaemonSet, by a Role limited to that DaemonSet's name.

**Confirmed:** 2026-12-18 (spec: nebari-dev/tapas `docs/superpowers/specs/2026-12-16-nebari-audit-logging-design.md`)

### An optional part of the chart is behind a values key that renders nothing when false, and a missing key is false
`chart/Chart.yaml` (`condition: mimir-distributed.enabled`, `condition: audit.enabled,lokiAudit.rollout_operator.enabled`), `chart/templates/mimir/statefulset.yaml:1`, `chart/templates/_helpers.tpl` (`nebari-lgtm-pack.audit.enabled`)

A subchart has a `condition`; the chart's own templates test the key. Helm leaves a dependency on when none of its condition keys exists, so a new optional subchart names a second condition key that the subchart's own defaults set to false, and the chart's templates read the key so that a missing parent map is false (`(.Values.audit | default dict).enabled`). `chart/tests/assert-rendering.sh` checks that the default render has none of it, and that a render with the previous release's values (as `--reuse-values` gives) renders nothing new.

**Confirmed:** 2026-12-18 (spec: nebari-dev/tapas `docs/superpowers/specs/2026-12-16-nebari-audit-logging-design.md`)

### Where a subchart's own RBAC is too broad, it is turned off and the chart renders narrower roles of its own
`chart/values.yaml` (`promtail.rbac.create: false`, `loki.sidecar.rules.enabled: false`, `lokiAudit.sidecar.rules.enabled: false`), `chart/templates/grafana-rbac.yaml`, `chart/templates/promtail-rbac.yaml`

The chart's roles read only what the component needs (ConfigMaps for Grafana's sidecars, discovery for Promtail) and are checked by `chart/tests/assert-rendering.sh` over the default, distributed and audit renders.

**Confirmed:** 2026-12-18

### The chart's templates take a subchart's names from the subchart itself, through `.Subcharts`
`chart/templates/grafana-rbac.yaml:11`, `chart/templates/promtail-rbac.yaml:34-35`, `chart/templates/_helpers.tpl` (`nebari-lgtm-pack.audit.lokiURL`, `nebari-lgtm-pack.audit.validate`)

A name, namespace or service account is computed by the subchart's own helper with the subchart's values, never copied, so it follows `nameOverride`, `fullnameOverride` and the subchart's rules.

**Confirmed:** 2026-12-18

### A chart used twice as a subchart is copied under a second name, not aliased
`chart/Chart.yaml` (the comment at `lokiAudit`), `chart/audit-loki-chart`, `scripts/update-audit-loki-chart.sh`, `chart/tests/assert-package.sh`

An alias is not enough: `helm package` writes each dependency to `charts/<chart name>/`, so two charts of one name end up in one folder and one of them is lost. The copy differs from the original only in its name. Helm also keeps one copy of each named template for all subcharts, so the two must hold the same helpers. `chart/tests/assert-rendering.sh` fails while they differ.

**Confirmed:** 2026-12-23

### Chart behaviour is tested by rendering, with `helm template` and `yq`, and no cluster
`chart/tests/assert-rendering.sh`

Each rule the chart promises is an assertion over a real render, and a value the chart refuses is a render that must fail with its message. People install the package, not the folder, so `chart/tests/assert-package.sh` renders both and compares them.

**Confirmed:** 2026-12-18
