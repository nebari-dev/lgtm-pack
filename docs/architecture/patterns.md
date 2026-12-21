# Confirmed patterns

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
