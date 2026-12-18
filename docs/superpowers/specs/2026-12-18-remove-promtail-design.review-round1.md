# Review: Remove Promtail: NIC's collector ships container logs

## Verdict
Not as written. The approach is right: NIC's collector reads the logs, lgtm-pack drops Promtail, and the override seam stays exporters-only. Two parts need fixing before the build starts. The biggest problem is the 0.4.0 safety check. It runs as a post-upgrade hook, after the same sync has already pruned Promtail, so it reports log loss and does not prevent it. That breaks the spec's own first anti-goal, and moving the check to a pre-upgrade hook is a small change. The second blocker is direct kubelet scraping. It is the default on every provider, yet the spec itself expects it to fail on kind, and NIC's local provider is kind. So that decision is still open, although Q7 is marked resolved. The other findings do not block.

## Findings

### F1: The 0.4.0 hook check reports log loss after it happens, so the "no silent loss" anti-goal is not met
**Severity:** major
**Block:** yes
**Where:** Method signatures, "lgtm-pack rollout hook Job"; Call stacks, "lgtm-pack 0.4.0 sync"; `chart/templates/otel-collector-config-patch.yaml` (SA, Role, RoleBinding and Job are all `helm.sh/hook: post-install,post-upgrade`)
**How it fails:** A cluster on lgtm-pack 0.3.1 or 0.3.2 with an older NIC (no `/var/log/pods` mount) bumps lgtm-pack to 0.4.0. Argo CD maps `post-upgrade` to PostSync, so the sync phase runs first and prunes the Promtail DaemonSet (`prune: true`, as in the reference deployment's `apps/pack-apps/lgtm-pack.yaml`). Only then does the hook Job find no mount and fail. The app shows "Sync failed", but the cluster now has no container logs, which is exactly what the anti-goal rules out ("must not end up with no container logs unless it chose that"). The spec's Design Risks row admits this but keeps the design.
**Smallest fix:** Move the check (and the SA, Role and RoleBinding it uses, with lower hook weights) to a separate `pre-install,pre-upgrade` hook Job. Argo CD runs it as PreSync and Helm runs it before any manifests change, so a failed check aborts the sync while Promtail is still running. Keep the restart in the existing post hook. The Role does not grow.
**Basis:** observed (hook annotations in `otel-collector-config-patch.yaml`; the spec's own risk row "It runs after Promtail has already been removed by the same sync"). Inferred: Argo CD's Helm hook mapping (pre-upgrade to PreSync, post-upgrade to PostSync). To check it, run the k3d upgrade 0.3.1 to 0.4.0 against the stub DaemonSet and confirm the Promtail DaemonSet still exists after the failed upgrade.

### F2: Direct kubelet scraping is the default on every provider, but it is expected to fail on NIC's local (kind) provider, and the planned test seam would not catch that
**Severity:** major
**Block:** yes
**Where:** Decisions, "Direct kubelet scraping"; Design Risks row 1; Test approach row "NIC collector on a cluster" ("real (kind in CI, any provider by hand)")
**How it fails:** NIC's local provider builds kind clusters (`pkg/providers/cluster/local/kind.go`). It sets no `serverTLSBootstrap` and adds no kubeadm kubelet patch, so each kubelet serves a self-signed certificate. With CA verification on (required by the anti-goal), every `kubernetes-cadvisor` and `kubernetes-kubelet` scrape on a fresh `nic deploy` local cluster fails TLS. Container CPU and memory panels in the Kubernetes Views dashboards go empty until someone finds and applies the proxy overlay by hand. The spec says itself that "kubeadm-based kind normally self-signs it", so this is the expected result, not a remote risk. The spec answers it with "stop and bring it to the user", which leaves Q7 open even though it is marked resolved. The seam that should catch this also does not run as described: NIC's CI runs only the user-journey library tests (`.github/workflows/ci.yml:97-105`, "They need NO cluster"). Journeys run by hand against a kubeconfig, so "kind in CI" proves nothing automatically. Hetzner (k3s), AKS and GKE certificate behavior is also unchecked.
**Smallest fix:** Decide per provider before building, and write the decision into the spec. One option is for NIC's kind config to set `serverTLSBootstrap: true` and approve kubelet-serving CSRs. That only helps new clusters, and it adds an approver. Another is for NIC to write the proxy-route values for providers whose certificates are known not to verify (at least `local`), so the fallback is not a manual overlay. Either way, run the spec's `curl --cacert` check on kind, k3s and one managed provider first. Fix the seam description too, or add a kind job that really runs the journey.
**Basis:** observed (`git show origin/main:pkg/providers/cluster/local/kind.go` has no kubelet TLS configuration; `git grep serverTLSBootstrap` finds nothing in NIC; NIC CI runs no cluster journeys). Inferred: kind kubelet certificates are self-signed. To falsify, run the spec's `curl --cacert ... https://$HOST_IP:10250/metrics` from a pod on a `nic deploy` local cluster.

### F3: The double-ingestion anti-goal rests on people reading NIC's release notes, when the override can enforce it
**Severity:** major
**Block:** no
**Where:** Decisions, "Order"; Architect Questions Q3, Q4
**How it fails:** NIC turns the preset on by default. Take any cluster on lgtm-pack 0.3.2 with `promtail.enabled` at its default `true`, where someone runs `nic deploy` with the new NIC without first reading the release note. Promtail and `filelog` now both ship every line, and the anti-goal "every log line in Loki twice" is violated with no signal. The reference deployment avoids this only because a person runs the steps in order. That same order forces the log gap in step 3.
**Smallest fix:** In 0.3.2, when `promtail.enabled` is true, have the override also set `service.pipelines.logs.receivers: [otlp]`. Lists are replaced on merge (ADR-0008), so this removes NIC's `filelog` from the pipeline while Promtail runs. It does not touch processors, so the issue #30 problem (losing `k8sattributes`) does not apply. When the switch is off, the override goes back to exporters only. NIC can then be upgraded in any order relative to 0.3.2, and turning Promtail off becomes one lgtm-pack change: the hook restarts the collector with `filelog` active, so the gap shrinks to the restart. Lgtm-pack 0.3.1 clusters remain exposed, so the NIC release note should say "upgrade lgtm-pack to 0.3.2 first". Journey 8's "renders as 0.3.1" then needs one expected difference in `relay.yaml`.
**Basis:** inferred (merge semantics from ADR-0008 and `otel-collector-config-patch.yaml`; NIC `base.yaml` logs receivers are `[otlp]`; the preset appends `filelog` at render time per `_config.tpl` `applyLogsCollectionConfig`). To falsify, render collector chart 0.143.0 with the preset on plus this override, run the collector with both `--config` files, and check with `print-config` or the debug exporter that the logs pipeline has only `otlp`.

### F4: `helm upgrade --reuse-values` from 0.3.x silently skips the new check
**Severity:** major
**Block:** no
**Where:** "`otelCollectorOverrides.requireContainerLogs`"; Data models (`requireContainerLogs: true` as a values.yaml default)
**How it fails:** A Helm CLI user upgrades 0.3.2 to 0.4.0 with `--reuse-values`. That flag ignores the new chart's defaults, so `otelCollectorOverrides.requireContainerLogs` is unset. A template guard written as `if .Values.otelCollectorOverrides.requireContainerLogs` evaluates false, the check does not run, Promtail is removed, and logs stop silently. The chart already protects against this flag for RBAC (`rbac.defaultsLoaded`), and that guard passes here because 0.3.1 values carry `defaultsLoaded: true`. The repo's own CI runs `helm upgrade ... --reuse-values` (`.github/workflows/test.yaml`, "Test that an upgrade keeps the generated password").
**Smallest fix:** In the template, treat unset as true, for example `ne .Values.otelCollectorOverrides.requireContainerLogs false`. Add a render case with the key set to null that shows the check still runs.
**Basis:** observed (`require-rbac-values` in `chart/templates/_helpers.tpl:180-184` checks only `defaultsLoaded`; CI uses `--reuse-values`). Inferred: the reuse-values semantics. To falsify, run `helm template` with `--set otelCollectorOverrides.requireContainerLogs=null` and inspect the Job script.

### F5: Adding `condition:` in 0.3.2 puts Chart.lock out of sync, and the release pipeline then fails
**Severity:** minor
**Block:** no
**Where:** Program layout, "lgtm-pack (0.3.2)" (lists `chart/Chart.yaml` but not `chart/Chart.lock`)
**How it fails:** Helm's lock digest covers the `condition` field. lgtm-pack's own CI runs `helm dependency update`, which rewrites the lock, so it passes. nebari-dev/helm-repository's release workflow runs `helm dependency build`, which refuses an out-of-sync lock, so 0.3.2 never gets published.
**Smallest fix:** Regenerate and commit `chart/Chart.lock` in the 0.3.2 change, and list it in the layout.
**Basis:** observed (on a scratch copy of `Chart.yaml` and `Chart.lock` with `condition: promtail.enabled` added, `helm dependency build` (v3.18.2) printed "the lock file (Chart.lock) is out of sync"; `helm-repository/.github/workflows/release-helm-charts.yml:63` runs `helm dependency build`).

### F6: Rolling the reference deployment back from 0.4.0 to 0.3.2 brings back double ingestion
**Severity:** minor
**Block:** no
**Where:** Program layout, the reference deployment `apps/pack-values/lgtm-pack.yaml` ("promtail.enabled: false, removed again at 0.4.0"); Rollout `none`
**How it fails:** the reference deployment moves to 0.4.0 and deletes `promtail.enabled: false`. Something goes wrong, and an operator sets `targetRevision` back to 0.3.2. Promtail comes back at its default `true` while NIC's `filelog` keeps running, so every line lands twice.
**Smallest fix:** Leave `promtail.enabled: false` in the reference deployment's values through 0.4.0. 0.4.0 ignores leftover keys (Q9), so this costs nothing. Delete it in a later cleanup. F3's guard would also cover this case.
**Basis:** inferred (from the spec's own step list and Q9). To falsify, render 0.3.2 with the reference deployment's 0.4.0 values file and look for the Promtail DaemonSet.

### F7: Installs without the override lose container logs on 0.4.0 with no signal
**Severity:** minor
**Block:** no
**Where:** "`otelCollectorOverrides.requireContainerLogs`" ("With `otelCollectorOverrides.enabled: false` there is no hook and so no check"); Decisions, "Installs without NIC"
**How it fails:** A standalone install with `otelCollectorOverrides.enabled: false` that relies on the bundled Promtail upgrades to 0.4.0. Promtail is removed, nothing checks or warns, and container logs stop. The anti-goal is scoped to NIC clusters, but this is the same silent loss for the one group the chart can no longer serve. The chart has no `templates/NOTES.txt`.
**Smallest fix:** Add a `NOTES.txt` line, printed when `otelCollectorOverrides.enabled` is false, that says the chart no longer ships container logs and links the bring-your-own-collector docs. Or state in Non-goals that a docs-only notice is accepted for these installs.
**Basis:** observed (`ls chart/templates` has no NOTES.txt; the hook template sits entirely inside `if .Values.otelCollectorOverrides.enabled`).

### F8: The trial does not check Loki's ingestion rate limit, which the OTLP path makes more likely to hit than Promtail did
**Severity:** minor
**Block:** no
**Where:** Design Risks row 3 (covers label limits only)
**How it fails:** Through `/otlp`, every line carries the resource and log attributes that are not index labels as structured metadata: `log.file.path` (the preset sets `include_file_path: true`), `k8s.pod.uid`, `log.iostream`, the `k8sattributes` extras and so on. That makes each line larger than Promtail's push for the same text. The reference deployment's `limits_config` keeps the default per-tenant ingestion rate. On a busy node, Loki returns 429. The exporter retries and then drops data. Grafana shows no error, and journey 1's 5-minute count can still look healthy.
**Smallest fix:** Add to the risk 3 trial: compare Loki's received bytes before and after, check `loki_discarded_samples_total` by reason, and check the collector's `otelcol_exporter_send_failed_log_records`. If the margin is thin, raise `ingestion_rate_mb` in lgtm-pack's Loki values or drop `include_file_path`.
**Basis:** inferred. To falsify, run the trial overlay on the reference deployment and confirm that `loki_discarded_samples_total{reason="rate_limited"}` stays at 0 under normal load.

## What holds up
- The override seam stays exporters-only, and the spec explains why `filelog` has to come from NIC's base config: the hostPath mounts exist only in chart values, and a receivers list in the override replaces NIC's. That matches `otel-collector-config-patch.yaml` and keeps the fix for issue #30 intact.
- `nodes/metrics` is the right replacement. The kubelet authorizer maps every path under `/metrics`, including `/metrics/cadvisor`, to the `metrics` subresource, so one rule covers both jobs. `K8S_NODE_IP` already exists in daemonset mode (`_pod.tpl:55-63` in chart 0.143.0, checked), so no new preset or `nodes/stats` is needed.
- Setting the full security context explicitly is correct and well grounded. The chart adds uid 0 only when `securityContext` is empty (`_pod.tpl:31-36`, checked). Restating it with dropped capabilities and a read-only root filesystem keeps the access Promtail has today, and `/var/lib/otelcol` is `DirectoryOrCreate` (`_pod.tpl:196-199`).
- The consumer inventory reproduces. NIC has no other `nodes/proxy` or scrape-job consumer, and no sibling pack in this workspace ships Loki queries on the old labels. The only old-label queries are the two the spec names (`local-development.md:80`, the reference deployment `RUNBOOK.md`).
