# Contracts

Interfaces other components or people depend on. Changing a contract updates its entry here
in the same PR.

### Chart value `promtail.enabled`
**Owner:** lgtm-pack · **Consumers:** the reference deployment's lgtm-pack values (sets it `false` once NIC's collector ships container logs, and keeps it through 0.5.0) (verified: n/a, new)
**Promises:** bool, default `true`. Unset, null or any non-bool value counts as `true`, everywhere it is read (the `promtail` dependency's `condition:`, `templates/promtail-rbac.yaml` and the logs receivers pin in `templates/otel-collector-config-patch.yaml`, through the `nebari-lgtm-pack.promtail-enabled` helper). With `true` the chart renders what 0.3.1 rendered plus `receivers: [otlp]` on the override's logs pipeline. With `false` the Promtail subchart, the `<release>-promtail-discovery` ClusterRole and its binding are not rendered, and the override's logs pipeline sets only exporters. The chart does not check whether anything else ships logs. 0.5.0 ignores the key.
**Since:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)

### Chart values `promtail.*` and `rbac.promtail.create`, and the Promtail objects they produce
**Owner:** lgtm-pack · **Consumers:** users' values files that tune Promtail; lgtm-pack's own docs and tests (verified: `grep -rn -i promtail chart/Chart.yaml chart/values.yaml chart/templates chart/tests docs/src dev examples Tiltfile README.md .github`)
**Promises:** in 0.3.x and 0.4.x, `promtail.*` is passed to the Promtail 6.17.1 subchart and `rbac.promtail.create` switches this chart's narrowed `<release>-promtail-discovery` ClusterRole and binding; `promtail.enabled: false` turns all of it off. 0.5.0 removes the subchart and both keys, and a values file that still sets them renders without error and without Promtail objects.
**Since:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md). Removed in 0.5.0.

### Content of `relay.yaml`: which pipeline keys the override sets
**Owner:** lgtm-pack · **Consumers:** NIC's collector (merges it over its base config), `chart/tests/assert-rendering.sh`, `.github/workflows/test.yaml`, `docs/src/content/docs/otel-collector.md` (verified: `grep -rn -e 'pipelines' -e 'relay.yaml' chart/templates chart/tests .github docs/src/content/docs/otel-collector.md`)
**Promises:** on NIC's three pipelines (`logs`, `traces`, `metrics`) the override sets only `exporters`, so NIC's receivers and processors survive the collector's list-replacing merge (issue #30). One exception: unless `promtail.enabled` is `false`, `logs` also sets `receivers: [otlp]`, which drops NIC's `filelog` receiver so Promtail and the collector never both ship container logs. Processors are never set. The override may also define pipelines of its own whose receiver is a connector. 0.5.0 is exporters-only on all three pipelines again.
**Since:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)

### Loki label names on container logs
**Owner:** lgtm-pack (Promtail's scrape config, from the subchart's defaults) · **Consumers:** `docs/src/content/docs/local-development.md`, the reference deployment's runbook, and any user's saved queries, alerts and dashboards, which cannot be listed (verified: `grep -rn -F -e '{namespace=' -e '{pod=' -e '{container=' -e '{job=' -e '{app=' chart/dashboards chart/templates chart/values.yaml docs/src README.md examples dev`)
**Promises:** container log streams carry Promtail's labels `namespace`, `pod`, `container`, `app`, `job` (`<namespace>/<app>`) and `node_name`, plus `instance` and `component` when the pod has the matching labels. Changes in 0.5.0, when NIC's collector ships the logs and the labels come from OTLP resource attributes (`k8s_namespace_name`, `k8s_pod_name`, `k8s_container_name`, ...).
**Since:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)

### Loki OTLP push endpoint `http://<release>-loki.<namespace>:3100/otlp`
**Owner:** lgtm-pack · **Consumers:** NIC's collector through the override's `otlphttp/loki` exporter, applications that push OTLP directly (verified: `grep -rn -e '3100/otlp' chart/templates docs/src`)
**Promises:** Loki accepts OTLP over HTTP at `http://<release>-loki.<namespace>.svc.cluster.local:3100/otlp`, without TLS or authentication inside the cluster. The override's logs exporter points at it.
**Since:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)
