# Review: Remove Promtail: NIC's collector ships container logs

## Verdict
Not as written, but the direction is right and the fixes are small. The biggest reason: the design still sends every line to Loki twice on clusters running lgtm-pack 0.3.1, the current security release, once they pick up the new NIC. Only a release note guards against it, so the "no line twice" anti-goal holds only for clusters that read the note. The same NIC change also puts container logs into the `logs` pipeline that every existing lgtm-pack version already routes to Loki. A different contract avoids the whole problem: NIC ships container logs in their own pipeline, and a pack has to opt in to it. That contract also makes 0.3.2, the receivers pin, the issue #30 deviation and the reference deployment rollback workaround unnecessary. Second, `promtail.enabled` has the same `--reuse-values` hole the design already fixed for `requireContainerLogs`, and I reproduced it: Promtail renders without its discovery role.

## Findings

### F1: NIC's preset puts container logs into a pipeline every lgtm-pack 0.3.x already routes to Loki, so 0.3.1 clusters get every line twice
**Severity:** major
**Block:** yes
**Where:** Decisions "Order"; contract "NIC's base logs pipeline includes container logs"; Q31
**How it fails:** A cluster runs lgtm-pack 0.3.1, the security release everyone was told to take, and its operator runs `nic deploy --regen-apps` with the new NIC without reading the release note. 0.3.1's `relay.yaml` sets only `logs.exporters: [otlphttp/loki]`, so NIC's `[otlp, filelog]` survives the merge, and `filelog` goes to Loki while Promtail is still running: every line twice, until someone notices and upgrades lgtm-pack. The same thing happens on rollback. Journey 9 documents a direct 0.3.1 to 0.4.0 upgrade, so a `helm rollback` or `targetRevision` revert from 0.4.0 returns to 0.3.1: Promtail comes back, and NIC's `filelog` is still in `logs`. The Q34 workaround only covers the reference deployment, because the reference deployment went through 0.3.2 with the switch off.
**Smallest fix:** Change the NIC contract to opt-in. NIC defines the `filelog` receiver, `file_storage`, the three hostPaths and the security context by hand, plus its own pipeline, `logs/containers: {receivers: [filelog], processors: [k8sattributes, memory_limiter, batch], exporters: [debug]}`. It cannot use the `logsCollection` preset for this: the preset always appends `filelog` to `logs`. lgtm-pack 0.4.0 sets `logs/containers.exporters: [otlphttp/loki]` whenever `requireContainerLogs` is not false, and drops Promtail in the same release.
- Old lgtm-pack versions never route the new pipeline, so there are no duplicates in any order and no duplicates on rollback.
- 0.3.2, `promtail.enabled`, the `[otlp]` pin, the ADR deviation, the "no third receiver" assumption, journey 8 and the reference deployment values workaround all go away. The four steps become two: a NIC release, then lgtm-pack 0.4.0.
- The cost is about 40 hand-written lines in NIC instead of a preset flag. There is also a new hazard: an override that names a pipeline the base config lacks stops the collector from starting (the existing comment in `otel-collector-config-patch.yaml` says so). The pre-upgrade check already guards this, and `requireContainerLogs: false` must also stop 0.4.0 from naming that pipeline.

If the preset approach stays, the anti-goal needs a stated exception for 0.3.1, and NIC's deploy should warn about it, not only its release note.
**Basis:** observed. `chart/templates/otel-collector-config-patch.yaml` (0.3.1 pipelines set only exporters). Collector chart 0.143.0 `templates/_config.tpl:249` (`append ... "filelog"` to `logs.receivers`, with no condition). NIC `pkg/nic/deploy.go:572-603`: the new `base.yaml` reaches a cluster only through `--regen-apps`, an operator action that is separate from the lgtm-pack version choice.

### F2: `promtail.enabled` missing under `--reuse-values` renders Promtail without its discovery role and without the receivers pin
**Severity:** major
**Block:** yes
**Where:** contract "Chart value `promtail.enabled`"; "Content of `relay.yaml`" ("rendered only while `promtail.enabled` is true"); layout `promtail-rbac.yaml` ("also off when promtail.enabled is false")
**How it fails:** A user runs `helm upgrade --reuse-values` from 0.3.1 to 0.3.2. Helm replaces the new defaults with 0.3.1's values (`_helpers.tpl:177-184` already relies on this), so `promtail.enabled` is absent. A `condition:` path that does not exist has no effect, so the Promtail subchart still renders (its own `values.yaml` has no top-level `enabled`). The templates gated on "promtail.enabled is true" see nil:
- the `<release>-promtail-discovery` ClusterRole and its binding disappear, so Promtail cannot list pods and ships nothing, with no error;
- the `logs.receivers: [otlp]` pin disappears, so with a new NIC, `filelog` also ships, and once the role is fixed every line arrives twice.

`rbac.defaultsLoaded` exists in 0.3.1, so the existing guard does not fire.
**Smallest fix:** Gate both on `ne .Values.promtail.enabled false`, matching the condition's own nil-as-enabled rule and Q32's treatment of `requireContainerLogs`. Add a `--set promtail.enabled=null` render case asserting that the role, binding and pin are all present. F1's alternative removes the switch entirely.
**Basis:** observed. On a scratch copy of the chart, I added `condition: promtail.enabled`, `promtail.enabled: true`, and `.Values.promtail.enabled` in the `promtail-rbac.yaml` gate. `helm template --set promtail.enabled=null` rendered DaemonSet `t-promtail` with no `t-promtail-discovery` role or binding. The default render had both, and `false` had neither.

### F3: The reference deployment trial cannot measure what the risk table asks it to, short of duplicating production logs
**Severity:** major
**Block:** no
**Where:** Design Risks rows for labels, Loki rate limit, memory and restart loss; test seam "lgtm-pack 0.3.2 with a NIC that has `filelog`"; Q24-Q26, Q36; layout `overlays/<trial>.yaml`
**How it fails:** Those rows say to turn the preset on with a temporary overlay, then query `{k8s_namespace_name="monitoring"}`, compare Loki received bytes and `loki_discarded_samples_total`, run `kubectl top` with `filelog` on, and run journey 3's counter across restarts.
- With lgtm-pack 0.3.2 and Promtail on (the seam row's state), the pin keeps `filelog` out of every pipeline. The receiver never starts: no labels, no extra bytes, no memory, no checkpoints, so every one of those checks passes vacuously.
- With 0.3.1 (the reference deployment's `main` today), the trial does start `filelog`, and production logs arrive twice for its duration.

Either way, the checks that are supposed to catch a Loki rate-limit drop or an OOM before cutover do not run before cutover.
**Smallest fix:** Run the measuring trial on a non-production NIC cluster with real load (the `deployment-tests.yml` AWS job, or a scratch EKS cluster) with Promtail absent. Alternatively, call the reference deployment step-3 cutover the measurement, with abort criteria (discards above zero, memory within X of the limit) and the rollback written down. Keep the reference deployment trial only for its "marker once with Promtail on" check.
**Basis:** inferred from the spec's own pin semantics (`relay.yaml` replaces `logs.receivers` with `[otlp]`) and the collector's rule that a receiver in no pipeline is not started. To falsify, run the trial overlay on 0.3.2 with the defaults and check whether `otelcol_receiver_accepted_log_records{receiver="filelog"}` ever appears on port 8888.

### F4: Loki's OTLP label names are Loki's defaults, not something the chart sets, and the mapping covers only three of the labels that change
**Severity:** minor
**Block:** no
**Where:** Decisions "Labels"; contract "Loki label names on container logs"; journey 4
**How it fails:** Journey 4 and the upgrade docs promise `{k8s_namespace_name=..., k8s_pod_name=..., k8s_container_name=...}` as a stream selector. Those names come from Loki 3.6.5's built-in `default_resource_attributes_as_index_labels`, which lgtm-pack never sets. If `k8s.pod.name` is not on that list (I believe it was dropped from the defaults for cardinality, but have not confirmed it), it is stored as structured metadata, and a stream selector on it returns nothing, with no error. A later Loki bump can change the list the same way. Separately, `service_name`, which Grafana's Logs Drilldown groups by, changes value too. Under Promtail, Loki derives it from `app`. Under OTLP it comes from `service.name`, which `filelog` does not set, or from discovery fallbacks. The upgrade docs' mapping leaves this out.
**Smallest fix:** Set `loki.loki.limits_config.otlp_config.resource_attributes` explicitly in lgtm-pack's values, so the chart owns the label contract, and add an `assert-rendering.sh` check for it. Add `service_name` (and `app`, `job`) to the upgrade docs' mapping.
**Basis:** inferred. Loki chart appVersion 3.6.5 (`charts/loki-6.53.0.tgz`), and lgtm-pack `values.yaml` has no `otlp_config`. To falsify, after the trial, run `curl .../loki/api/v1/labels` and `.../label/service_name/values` and check whether `k8s_pod_name` is listed.

### F5: Collector clusters without lgtm-pack gain node access that nothing had before
**Severity:** minor
**Block:** no
**Where:** Anti-goals ("Giving NIC's collector a new kind of node access that Promtail did not already have"); "Production: container logs, NIC without lgtm-pack"
**How it fails:** On a NIC cluster with no lgtm-pack, Promtail never ran. With the preset on by default, the collector there becomes a uid-0 pod with every container's logs mounted and a writable host folder, and its only output is the `debug` exporter at `basic`. That is new node access, and the anti-goal as worded forbids it. It also adds CPU and memory cost on every node for logs that go nowhere.
**Smallest fix:** Reword the anti-goal to "on clusters where Promtail ran", and record the no-pack case as an accepted cost in the NIC PR next to the ADR-0010 deviation. Or put the hostPaths behind an overlay and have lgtm-pack's check message name that overlay.
**Basis:** observed. Collector chart `templates/_pod.tpl:148-159,191-204` (the mounts follow only the preset flag). NIC `base.yaml` has no condition on any pack.

## What holds up
- **The explicit security context.** Collector chart `_pod.tpl:31-35` adds uid 0 only when `securityContext` is empty, and drops nothing in that case. Setting it in full is the only way to get root without the default capabilities, and it matches Promtail's observed context.
- **The pre-upgrade check.** The new pre-install/pre-upgrade Job, with its own ServiceAccount and a get-only Role, stops the sync before Promtail is pruned. Its `ne ... false` test is correct under Go's template `ne`, where a nil first argument compares unequal without an error, so `--reuse-values` from 0.3.x still runs it.
- **`KubeletDirectScrape` on `InfraSettings`.** It follows the existing `StorageClass` / `LonghornEnabled` path (`writer.go:168-176`). Every `.yaml` under `templates/` already goes through `processTemplate` (`writer.go:619`), so making the collector `base.yaml` conditional needs no new rendering machinery. Proxy as the zero value is the safe default.
- **The committed fixture.** Rendering NIC's collector values into a fixture keeps lgtm-pack CI independent of NIC's toolchain. Each change to NIC's collector values becomes a reviewable diff.
