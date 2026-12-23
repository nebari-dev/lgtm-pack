# Remove Promtail Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Container logs on NIC clusters reach the pack's Loki through NIC's OTel collector, lgtm-pack 0.5.0 ships no Promtail, and NIC's collector stops using `nodes/proxy` wherever direct kubelet scraping is verified.

**Architecture:** Four ordered steps across three repos (spec "Decisions", Order): lgtm-pack 0.3.2 adds `promtail.enabled` and pins the logs receivers while Promtail is on; NIC adds a per-provider kubelet route and the `logsCollection` preset; the reference deployment moves and cuts over; lgtm-pack 0.5.0 removes Promtail behind a pre-upgrade check. Each slice leaves every repo's `main` deployable.

**Tech Stack:** Helm 3, `yq` v4, bash render tests, GitHub Actions on k3d (lgtm-pack); Go `text/template`, table-driven Go tests, pytest user journeys (NIC); Argo CD GitOps (the reference deployment); OpenTelemetry Collector chart 0.143.0; Loki 3.7.11 (Loki chart 22.6.0, from lgtm-pack 0.4.0; 3.6.5 and chart 6.53.0 before it).

**Spec:** `docs/superpowers/specs/2026-12-18-remove-promtail-design.md` (approved 2026-12-18, `**Model routing:** on`). Review files beside it. Architect Questions Q1-Q50 and Review Decisions are settled.

**Release numbers (changed 2026-12-22):** Promtail is removed in lgtm-pack 0.5.0, not 0.4.0. lgtm-pack#60 takes 0.4.0 for the chart dependency bumps. Where the spec says 0.4.0, read 0.5.0. Slices 1 to 4 below keep the text they were executed with. This assumes lgtm-pack#60 is released as 0.4.0 before Slice 8 starts; it is approved but not merged. If it does not land, revisit the versions in Slices 8 and 9.

## Journeys

| # | Item | Proof | Check method | Evidence |
|---|------|-------|--------------|----------|
| 1 | Container logs from every namespace reach Loki on NIC with lgtm-pack 0.5.0, and Promtail isn't installed | Loki query of line counts per namespace over 5m lists every namespace with running pods; `kubectl get ds -A` shows no Promtail | narrated: the reference deployment, Loki port-forward, `count_over_time` by namespace query plus `kubectl` output | |
| 2 | Each log line arrives once | A unique marker line written by a test pod appears exactly once in Loki | narrated: `kubectl run` echoing a UUID, Loki query count equals 1 | |
| 3 | A collector restart loses no lines | A test pod writes a numbered line every second; restart the collector DaemonSet; every number appears in Loki with none missing | narrated: counter pod, `kubectl rollout restart`, Loki query and gap check | |
| 4 | Logs can be filtered by namespace, pod and container with the new label names, and the docs show how | `{k8s_namespace_name="x", k8s_pod_name="y", k8s_container_name="z"}` returns that container's lines; the docs contain the query | narrated: Loki query output plus docs `grep` | |
| 5 | Kubernetes Views dashboards still show cAdvisor and kubelet data | `container_cpu_usage_seconds_total` and `kubelet_running_pods` have current samples for every node in Mimir; Pods dashboard panels render data | narrated: Mimir query per node plus Grafana panel screenshot | |
| 6 | On direct-route providers NIC's collector cannot use `nodes/proxy` or read Secrets; on proxy-route providers (`local`, `gcp`, `existing`) it cannot read Secrets and the docs say it keeps `nodes/proxy` | On the reference deployment (direct), `kubectl auth can-i get nodes --subresource=proxy` and `get/list secrets` answer `no` for the collector service account; on a proxy-route render, the ClusterRole has `nodes/proxy` and no Secrets rule, and the NIC docs name the three providers | narrated: `can-i` transcript on the reference deployment; automated: NIC render tests for both routes | |
| 7 | lgtm-pack 0.5.0 renders no `nodes/proxy` and no Promtail objects | `assert-rendering.sh` fails on any `nodes/proxy` rule and on any object whose name contains `promtail` | automated: `chart/tests/assert-rendering.sh` | |
| 8 | On 0.3.2, `promtail.enabled: false` removes Promtail and its role; the default renders as 0.3.1 does, except the `relay.yaml` logs receivers pin | Render with the switch off has no Promtail objects and an exporters-only override; default render matches 0.3.1 apart from chart version labels and `service.pipelines.logs.receivers: [otlp]` in `relay.yaml` | automated: new `assert-rendering.sh` cases plus a rendered-output `diff` between 0.3.1 and 0.3.2 with the Grafana password pinned | |
| 9 | Upgrade from 0.3.1 to 0.5.0 following the docs works; a short gap during the upgrade is fine | Following the upgrade section step by step on k3d (0.3.1 to 0.5.0 with NIC's collector config) ends with logs flowing and no Promtail | narrated: k3d transcript of each documented step plus Loki query | |
| 10 | On NIC without lgtm-pack, the collector reads logs without printing each line again, and stays within its limits | Collector stdout shows only `basic` summaries, not log bodies; `kubectl top` shows it below its 512Mi and 250m limits on the reference deployment and kind | narrated: collector log excerpt plus `kubectl top pod` | |
| 11 | Docs explain how to send logs to the pack's Loki without NIC | The docs section exists and its example collector config gets logs into Loki on a plain k3d cluster | narrated: apply the documented config on k3d, Loki query | |

## Global Constraints

- lgtm-pack is public. Nothing committed to lgtm-pack (this plan included) names the reference deployment's cluster, hosts, account, AWS profile, region or runbook details. Write "the reference deployment" and `<gitops-repo>`. Reference-cluster access comes from a scratch kubeconfig in `$REF_KUBECONFIG`, made as the reference deployment's own RUNBOOK says; never the operator's default kubeconfig.
- Versions: Promtail subchart `6.17.1`; collector chart `0.143.0`; collector image `otel/opentelemetry-collector-k8s:0.143.0`; Loki chart `6.53.0` (Loki 3.6.5) in lgtm-pack 0.3.2, `22.6.0` (Loki 3.7.11) from 0.4.0 (lgtm-pack#60); lgtm-pack `0.3.2`, then `0.4.0` (lgtm-pack#60, not part of this plan), then `0.5.0`; `kubeVersion: ">=1.29.0-0"` unchanged.
- `promtail.enabled` is read with `ne .Values.promtail.enabled false` (bool only, matching Helm's `condition:`). `otelCollectorOverrides.requireContainerLogs` is read so that only an explicit false skips the check (see Review Focus 1).
- The override sets only `exporters` on NIC's `logs`, `traces`, `metrics`, except `logs.receivers: [otlp]` in 0.3.2 exactly while `promtail.enabled` is not false (Q42). Processors are never set.
- No `insecure_skip_verify` anywhere. The collector never gets a Secrets rule on either route.
- Collector resources stay `requests: cpu 50m, memory 256Mi; limits: cpu 250m, memory 512Mi`.
- Hook waits for the DaemonSet: up to 5 minutes (60 x 5s), both hooks.
- Cutover abort criteria (verbatim, spec Q46): any `loki_discarded_samples_total` increase, collector memory within 20% of its limit, or `otelcol_exporter_send_failed_log_records_total` increasing. Rollback: `promtail.enabled: true`.
- Loki index-label list: Loki's 18 built-in attributes in the spec's order, with `ignore_defaults: true`. The list is the same in 3.6.5 and 3.7.11 (`pkg/loghttp/push/otlp_config.go` compared at both tags, 2026-12-22).
- Commits: no AI attribution; `CLAUDE.md` never committed; no em dashes in any text. Ask before each commit whether to commit all changes or only the slice's.
- OpenTelemetry: nothing new to instrument (spec Decisions); the collector's own metrics on 8888 are the observability for this work.

## Review Focus

1. A value set as the string `"false"` (Argo CD `helm.parameters`, `--set-string`) for `otelCollectorOverrides.requireContainerLogs`: a person expects it to opt out. Template tests `ne (toString .Values.otelCollectorOverrides.requireContainerLogs) "false"`, so bool `false` and string `"false"` skip, null and missing run. Test in Task 22.
2. `promtail.enabled` as the string `"false"`: Helm's `condition:` ignores non-bool values and keeps Promtail, so the pin and role must stay too (no Promtail without its role, no Promtail without the pin). Test in Task 1.
3. A non-default `otelCollectorOverrides.namespace` or `daemonSetName`: the check Job, its Role's `resourceNames` and its wait loop must all follow them. Test in Task 22.
4. The collector reading its own container's log (a feedback loop that grows with every line it ships): the preset excludes it; a person expects no `k8s_container_name="opentelemetry-collector"` stream in Loki. Test in Task 18.
5. A values file that sets its own `loki.loki.limits_config.otlp_config.resource_attributes.attributes_config`: lists replace on merge, so the user's list wins whole; a person expects their list, not a mix. Test in Task 23, and said in the docs (Task 26).

---

## Slice Map

| # | Slice | Repos | PRs | Depends on | Journeys |
|---|---|---|---|---|---|
| 1 | lgtm-pack 0.3.2: `promtail.enabled` and the logs receivers pin | lgtm-pack | lgtm-pack#57 | - | 8 |
| 2 | NIC expand: per-provider kubelet route, every provider still on proxy | NIC | NIC#848 | - | 6 |
| 3 | NIC: collector reads container logs | NIC | NIC#849 | 1 | 10 |
| 4 | NIC migrate: aws, azure, hetzner scrape kubelets directly | NIC | NIC#851 | 2, 3 | 5, 6 |
| 5 | Reference deployment on 0.3.2 and the new NIC, Promtail still shipping | gitops | gitops#S5 | 1, 4 | 2, 5, 6 |
| 6 | Reference deployment cutover: Promtail off | gitops | gitops#S6 | 5 | 2, 3, 4, 10 |
| 7 | lgtm-pack CI and Tilt run NIC's real collector from a pinned fixture | lgtm-pack | lgtm-pack#S7 | 3 | 2 |
| 8 | lgtm-pack 0.5.0: Promtail removed behind a pre-upgrade check | lgtm-pack | lgtm-pack#S8 | 4, 6, 7 | 4, 7, 9, 11 |
| 9 | Reference deployment on 0.5.0 | gitops | gitops#S9 | 8 | 1, 2, 3, 4, 5, 6, 10 |

Merge order: lgtm-pack#S1 (release 0.3.2) and NIC#S2 in parallel -> NIC#S3 -> NIC#S4 -> gitops#S5 -> gitops#S6; lgtm-pack#S7 after NIC#S3 -> NIC tagged release carrying S3 and S4 (maintainers cut it; not a slice) and lgtm-pack#60 (release 0.4.0) -> lgtm-pack#S8 (release 0.5.0) -> gitops#S9.

`gitops` is `<gitops-repo>`, the reference deployment's private repo; its PRs never link back by name from lgtm-pack.

**Breaking contracts, phase by slice:** `promtail.*` values: expand 1, migrate 6, contract 8. Loki label names: expand 3, migrate 6, contract 8. Collector ClusterRole and scrape route: expand 2, migrate 4, contract 5 (the old permission leaves the first live cluster; `nodes/proxy` stays only on the proxy-route providers by design).

---

## Slice 1: lgtm-pack 0.3.2: `promtail.enabled` and the logs receivers pin
**Goal:** Operators can turn Promtail off with one value, and while it is on, NIC's future `filelog` receiver cannot double-ship lines.
**Repos / branches:** lgtm-pack: `feat/promtail-switch` (base: main; stacked on `feat/remove-promtail` if lgtm-pack#54 has not merged)
**PRs:** lgtm-pack#57 "Add promtail.enabled and pin the collector's logs receivers while Promtail runs" (links spec + plan)
**Depends on:** -
**Contracts touched:** Chart value `promtail.enabled`, Chart values `promtail.*` and `rbac.promtail.create`, and the Promtail objects they produce (expand), Content of `relay.yaml`: which pipeline keys the override sets
**Docs updated:** lgtm-pack: docs/architecture/contracts.md (new: Chart value `promtail.enabled`; Content of `relay.yaml`: which pipeline keys the override sets; Loki label names on container logs; Loki OTLP push endpoint `http://<release>-loki.<namespace>:3100/otlp`), AGENTS.md (pointer), docs/architecture/patterns.md (On NIC's three pipelines (`logs`, `traces`, `metrics`) lgtm-pack's override sets only `exporters`, so NIC's receivers and processors survive (issue #30); a render test enforces it for those three. Pipelines the override defines itself are not covered by the rule; A subchart role that grants too much is turned off and replaced by a narrower template in this chart, switched by `rbac.<component>.create`; A default that an upgrade with `--reuse-values` would drop is guarded in the template, so the safe behavior holds when the key is missing. A subchart `condition:` already treats a missing key as enabled; No role the chart renders may grant Secrets, `nodes/proxy`, exec, token minting or a wildcard subresource; a render test enforces it; The chart acts on NIC's collector DaemonSet only from Helm hook Jobs, each with its own ServiceAccount and a Role that names that one DaemonSet), docs/src/content/docs/configuration.md, docs/src/content/docs/otel-collector.md
**Advances journeys:** 8
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| render | `helm dependency update chart && bash chart/tests/assert-rendering.sh` | `All rendering assertions passed.` |
| lint | `helm lint chart --set nebariapp.enabled=false && helm lint chart --set nebariapp.enabled=false --set mimir-distributed.enabled=true` | 0 failures, both modes |
| 0.3.1 diff (journey 8) | Task 2 Step 1 command | exactly one changed line: `+          receivers: [otlp]` |
| pin on k3d | Task 2 Steps 2-5 | marker once with Promtail on (Promtail labels); after `promtail.enabled=false`, a second marker once under `k8s_namespace_name` |
| docs | `make docs-build && make docs-check-links` | build succeeds, no broken links |

**Validation evidence (2026-12-18, uncommitted working tree on `feat/promtail-switch`, kind in place of k3d):**
| Step | Result |
|---|---|
| render | `All rendering assertions passed.` (both Mimir modes, plus the new OFF/NULL/STR cases) |
| lint | `1 chart(s) linted, 0 chart(s) failed`, both modes |
| 0.3.1 diff (journey 8) | one hunk: `858a859 >           receivers: [otlp]` (version set to 0.3.1 in a copy before rendering; see Task 2 Step 1) |
| pin on kind | collector live config `logs.receivers: [otlp, filelog]`, override merged. Promtail on: `sum(count_over_time({namespace="default"} \|= "$M" [10m]))` = 1 with Promtail labels (`namespace`, `pod`, `container`, `job`, `node_name`); `{k8s_namespace_name="default"}` empty. After `promtail.enabled=false`: `{k8s_namespace_name="default"} \|= "$M2"` = 1; `{namespace="default"}` empty |
| docs | `make docs-build`: 11 pages built; `make docs-check-links`: `LINKS_OK` |

**Checkpoint review:** fable-reviewer, base 6af7ef2, working tree. No blocking findings. C1 (minor): README step 3 and the `otelCollectorOverrides` comment in `values.yaml` still said the override sets only exporters; fixed with the one-clause exception. C2 (minor): `examples/argocd-application.yaml` (two lines) and `deployment.md:35` still pinned `targetRevision: 0.3.1`; bumped to 0.3.2, as the 0.3.1 release commit did. C3 (minor): the helper deviation's reason wrongly said `ne` fails on null; reworded to the string case. C4 (minor): slice uncommitted until the user answers the commit question. Reviewer independently reproduced journey 8 (one line, both Mimir modes), the helper and `condition:` agreeing for default, `false`, null, `"false"`, `0`, `"true"`, `Chart.lock` digest in sync, and no processors set. Undeclared deviations added to `## Deviations`.

### Task 1: `promtail.enabled` switch and the receivers pin
**Rating:** complex

**Files:**
- Modify: `chart/Chart.yaml` (version `0.3.2`; `condition: promtail.enabled` on the promtail dependency), `chart/Chart.lock` (regenerated by `helm dependency update chart`)
- Modify: `chart/values.yaml:594-610` (`promtail.enabled: true` with a comment: unset counts as true; 0.4.0 ignores it)
- Modify: `chart/templates/promtail-rbac.yaml:9` (gate)
- Modify: `chart/templates/otel-collector-config-patch.yaml:53-55` (pin) and its header comment (the one exception)
- Test: `chart/tests/assert-rendering.sh:84-95` and new cases after it

**Interfaces:**
- Produces: value `promtail.enabled` (bool, default `true`); `relay.yaml` `service.pipelines.logs.receivers: [otlp]` rendered unless `promtail.enabled` is bool `false`.

- [ ] **Step 1: Replace the exporters-only loop (lines 84-95) with the Q42 rule and add the switch cases**

```bash
# relay_of <var-name>: the override's relay.yaml
relay_of() { yq 'select(.kind == "ConfigMap" and .metadata.name == "opentelemetry-collector-overrides") | .data."relay.yaml"' <<<"${!1}"; }
# pipeline_keys <var-name> <pipeline>: sorted keys of one override pipeline
pipeline_keys() { relay_of "$1" | yq ".service.pipelines.$2 | keys | sort | join(\",\")"; }
promtail_objects() { yq -N 'select((.metadata.name // "") | test("promtail")) | .kind + "/" + .metadata.name' <<<"${!1}"; }

OFF_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set promtail.enabled=false)"
NULL_OUT="$(helm template test "$CHART" --set nebariapp.enabled=false --set promtail.enabled=null)"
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
```

- [ ] **Step 2: Run it; expect FAIL** on `logs must set exporters and receivers` (DEFAULT_OUT).

Run: `bash chart/tests/assert-rendering.sh`

- [ ] **Step 3: Implement.** `Chart.yaml`: version `0.3.2`, `condition: promtail.enabled`. `values.yaml`: `promtail.enabled: true`. `promtail-rbac.yaml`: `{{- if and .Values.rbac.promtail.create (not .Values.promtail.rbac.create) (ne .Values.promtail.enabled false) }}`. Override: under `logs:` add `{{- if ne .Values.promtail.enabled false }}` `receivers: [otlp]` `{{- end }}` above `exporters`, with a comment citing the spec decision (drops NIC's `filelog` while Promtail ships; processors untouched). Update the header comment's "Pipelines set ONLY exporters" paragraph to name the one exception. Run `helm dependency update chart` and keep the regenerated `Chart.lock`.

- [ ] **Step 4: Run `bash chart/tests/assert-rendering.sh`; expect** `All rendering assertions passed.`

- [ ] **Step 5: Docs.** `configuration.md`: a `promtail.enabled` row (default `true`; `false` removes Promtail, its role and binding, and the receivers pin; unset counts as `true`; ignored from 0.4.0). `otel-collector.md`: the rendered override shows `receivers: [otlp]` under `logs` with one sentence on why. Bootstrap `docs/architecture/contracts.md` (entries per registries.md for the four contracts in Docs updated, labels described as they are today: Promtail's `namespace`, `pod`, `container`, `app`, `job`, `node_name`), `docs/architecture/patterns.md` (the five promoted patterns, each `**Confirmed:** 2026-12-18 (spec: docs/superpowers/specs/2026-12-18-remove-promtail-design.md)`), and `AGENTS.md` with the registries.md pointer.

- [ ] **Step 6: Commit** (after asking which changes to include): `git add chart docs/architecture AGENTS.md docs/src/content/docs && git commit -m "Add promtail.enabled and pin the collector's logs receivers while Promtail runs"`

### Task 2: Prove 0.3.2 against 0.3.1 and against a collector with `filelog`
**Rating:** routine

**Files:** none committed. Evidence goes in the plan.

**Interfaces:**
- Consumes: Task 1's chart. NIC `origin/main` `base.yaml` (no template directives on `86c517f3`, so it is valid values as-is).

- [ ] **Step 1: Journey 8 diff.**

```bash
S=$(mktemp -d); git worktree add "$S/v031" nebari-lgtm-pack-0.3.1 && helm dependency build "$S/v031/chart"
cp -r chart "$S/new" && sed -i 's/^version: 0.3.2/version: 0.3.1/' "$S/new/Chart.yaml"
r() { helm template test "$1" --set nebariapp.enabled=false --set grafana.adminPassword=pinned-for-diff | grep -vE '^[[:space:]]*#'; }
diff <(r "$S/v031/chart") <(r "$S/new"); git worktree remove "$S/v031"
```
Expected: one hunk, `+          receivers: [otlp]`. Comment lines are filtered out: the template's header comment renders into the output, and Task 1 rewrites it. The version is set back to 0.3.1 in a copy before rendering, not replaced with `sed` afterwards: Mimir's `checksum/config` hashes a ConfigMap that carries the chart version label.

- [ ] **Step 2: k3d with NIC's collector plus the preset.** `k3d cluster create pin --wait`; `kubectl create ns monitoring`; `helm install opentelemetry-collector opentelemetry-collector --repo https://open-telemetry.github.io/opentelemetry-helm-charts --version 0.143.0 -n monitoring -f <(git -C ../nebari-infrastructure-core show origin/main:pkg/argocd/templates/values/opentelemetry-collector/base.yaml) --set presets.logsCollection.enabled=true --set presets.logsCollection.storeCheckpoints=true`. (`storeCheckpoints` makes the chart run as uid 0, so `filelog` can read; without it the "once" result would mean nothing.)
- [ ] **Step 3:** `helm install lgtm-pack chart -n default --set nebariapp.enabled=false --set grafana.envFromConfigMaps=null --set grafana.envValueFrom=null --timeout 10m`. Expected: collector pods Ready after the rollout hook; `kubectl -n monitoring logs ds/opentelemetry-collector-agent | grep -i error` empty.
- [ ] **Step 4:** `M=$(uuidgen); kubectl run marker --image=busybox --restart=Never -- echo "$M"`; after 30s, Loki `count_over_time({namespace="default"} |= "$M" [10m])` sums to 1 and `{k8s_namespace_name="default"} |= "$M"` returns nothing.
- [ ] **Step 5:** `helm upgrade lgtm-pack chart --reuse-values --set promtail.enabled=false`; `M2=$(uuidgen); kubectl run marker2 --image=busybox --restart=Never -- echo "$M2"`; expected `{k8s_namespace_name="default"} |= "$M2"` count 1, `{namespace="default"} |= "$M2"` nothing. Paste both query outputs. `k3d cluster delete pin`.

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Slice 2: NIC expand: per-provider kubelet route, every provider still on proxy
**Goal:** NIC can render a direct kubelet route with `nodes/metrics` and no `nodes/proxy`, chosen by a provider capability that no provider sets yet, so every cluster renders today's collector values.
**Repos / branches:** NIC: `feat/collector-kubelet-route` (base: main)
**PRs:** NIC#848 "Choose the collector's kubelet scrape route per provider" (links lgtm-pack spec + plan)
**Depends on:** -
**Contracts touched:** Collector ClusterRole rules and kubelet scrape route, per provider (expand), Provider capability `cluster.InfraSettings.KubeletDirectScrape`, copied to `TemplateData`
**Docs updated:** NIC: docs/architecture/contracts.md (new; Collector ClusterRole rules and kubelet scrape route, per provider; Provider capability `cluster.InfraSettings.KubeletDirectScrape`, copied to `TemplateData`; Collector DaemonSet name `opentelemetry-collector-agent` in `monitoring`; Series from jobs `kubernetes-cadvisor` and `kubernetes-kubelet`), AGENTS.md (pointer), docs/adr/0021-provider-differences-reach-templates-as-infrasettings.md (NIC's `values/<app>/base.yaml` files are Go templates rendered with `TemplateData`; what differs by provider reaches them as a field each cluster provider sets in `cluster.InfraSettings` (for example `StorageClass`, `LonghornEnabled`), not as a switch on the provider's name)
**Advances journeys:** 6
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| unit | `go test ./pkg/argocd/... ./pkg/providers/...` | pass |
| checks | `make check` | pass |
| unchanged output | Task 5 Step 5 command | no diff between `origin/main`'s `base.yaml` and the render with `KubeletDirectScrape=false` |
| #687 | `gh pr list -R nebari-dev/nebari-infrastructure-core --search 687 --state open` | no open PR rewriting the scrape jobs; if one exists, stop and ask (Q21) |

**Validation evidence (2026-12-21, uncommitted working tree on NIC `feat/collector-kubelet-route` from `86c517f3`):**
| Step | Result |
|---|---|
| unit | `go test ./pkg/argocd/... ./pkg/providers/... -count=1`: every package `ok` |
| checks | `make check`: exit 0, `All checks passed successfully` (lint 0 issues) |
| unchanged output | `diff` of `origin/main`'s `base.yaml` against `NIC_DUMP_OTEL=1` proxy render: 47 changed lines, 0 of them outside comment or blank lines |
| #687 | `gh pr list ... --search 687 --state open`: 0 PRs. A local, unpushed #687 worktree edits the same file (pods job, tolerations); reported to the user, not touched |

**Checkpoint review:** fable-reviewer, base `86c517f3`, working tree. No blocking findings. C1 (minor): the template comment named local, gcp and existing as the proxy-route providers while all six are on proxy until Slice 4; reworded to "every provider that leaves KubeletDirectScrape unset", pointing at contracts.md. C2 (minor): ADR-0026 called this the first provider-dependent values file, but `keycloak/base.yaml` already substitutes `KeycloakBasePath`; reworded. C3 (minor): open NIC PRs #831 and #795 edit the same `base.yaml`; controller read both diffs: comments and image pins only, no rules or jobs, so at most a textual conflict. C4 (minor): no NIC test pins that chart 0.143.0 injects `K8S_NODE_IP` (it does when `kubernetesAttributes` is on in daemonset mode); carried to Slice 4 as a note. Reviewer reran the unchanged-output diff and rendered the direct route through chart 0.143.0: `nodes/metrics` and no `nodes/proxy`, no Secrets rule, `K8S_NODE_IP` from `status.hostIP`. After the C1 and C2 edits: `go test ./pkg/argocd/` ok, unchanged-output diff still 0 non-comment lines.

### Task 3: Read the collector's `base.yaml` only after rendering it
**Rating:** routine

**Files:**
- Create: `pkg/argocd/otel_collector_test.go`
- Modify: `pkg/argocd/writer_test.go:1541-1590` (base fragments of `TestWriteApplication_OtelCollector_OverridesExtensionPoint`), `pkg/argocd/writer_test.go:2033-2040` (collector row of `TestFoundationalResourceDefaults`)

**Interfaces:**
- Produces: `func renderOtelBase(t *testing.T, direct bool) (raw string, values map[string]any)` in `otel_collector_test.go`: `seamTemplateData()` with `KubeletDirectScrape` set, through `processTemplate("values/opentelemetry-collector/base.yaml", ...)`, then `yaml.Unmarshal` (`github.com/goccy/go-yaml`, as `renderValuesMap` does). Tasks 5 and 6 use it.

- [ ] **Step 1:** Move the base-content fragments of the overrides test and the collector resources row to `renderOtelBase` output, run for both `direct` values (table-driven). Until Task 4 adds the field, the helper ignores `direct`.
- [ ] **Step 2:** `go test ./pkg/argocd/ -run 'OtelCollector|FoundationalResourceDefaults|OtelBase'`: pass (pure refactor, same assertions).
- [ ] **Step 3: Commit:** `git commit -m "Read the collector's base values only after rendering them"`

### Task 4: `KubeletDirectScrape` capability
**Rating:** routine

**Files:**
- Modify: `pkg/providers/cluster/provider.go:92` (field on `InfraSettings`, doc comment in the style of `GatewayHostAddress`)
- Modify: `pkg/argocd/writer.go:59-150` (`TemplateData.KubeletDirectScrape bool`), `pkg/argocd/writer.go:166-180` (`NewTemplateData` copies it)
- Test: `pkg/argocd/writer_test.go:112` (`TestNewTemplateData_WithInfraSettings`), provider tests in `pkg/providers/cluster/{aws,azure,hetzner,gcp,local,existing}/provider_test.go`

**Interfaces:**
- Produces: `cluster.InfraSettings.KubeletDirectScrape bool` and `argocd.TemplateData.KubeletDirectScrape bool`. Zero value means the proxy route.

- [ ] **Step 1: Failing tests.** `TestNewTemplateData_WithInfraSettings` gains a case `KubeletDirectScrape: true` -> `data.KubeletDirectScrape == true`. Each provider's InfraSettings test gains `KubeletDirectScrape == false` (all six, this slice).
- [ ] **Step 2:** `go test ./pkg/argocd/ ./pkg/providers/...`: FAIL, unknown field.
- [ ] **Step 3:** Add the two fields and the copy in `NewTemplateData`.
- [ ] **Step 4:** Tests pass.
- [ ] **Step 5: Commit:** `git commit -m "Add the KubeletDirectScrape provider capability"`

### Task 5: Route branches in `base.yaml`
**Rating:** complex

**Files:**
- Modify: `pkg/argocd/templates/values/opentelemetry-collector/base.yaml:15-36` (`clusterRole.rules`), `:96-135` (the two jobs) and their comments
- Test: `pkg/argocd/otel_collector_test.go` (`TestOtelCollectorBase_KubeletRoute`)
- Create: `docs/architecture/contracts.md`, `docs/adr/0021-provider-differences-reach-templates-as-infrasettings.md`; Modify: `AGENTS.md` (pointer line), `docs/adr/README.md` (index row)

**Interfaces:**
- Consumes: `renderOtelBase` (Task 3), `TemplateData.KubeletDirectScrape` (Task 4).
- Produces: the rendered route the providers pick in Slice 4.

Builder decisions (spec "Left to the builder"), made here: keep `role: node` discovery with the `keep` on `${env:K8S_NODE_NAME}` and the `labelmap`, so node labels on the series survive; direct route sets `__address__` to `${env:K8S_NODE_IP}:10250` and `__metrics_path__` to `/metrics/cadvisor` and `/metrics`, `scheme: https`, the same `ca_file` and `bearer_token_file`; rules on the direct route are `nodes` get/list/watch plus `nodes/metrics` get. No `nodes/stats` (no `kubeletstats` receiver).

- [ ] **Step 1: Failing test**, table-driven over `direct` in `{true, false}`:
  - both: no rule's resources contain `secrets`; raw output has no `insecure_skip_verify`; job names `kubernetes-cadvisor` and `kubernetes-kubelet` present; `config.service.pipelines.logs.receivers == [otlp]`.
  - direct: rules contain `nodes/metrics` and no `nodes/proxy`; both jobs' `__address__` replacement is `${env:K8S_NODE_IP}:10250`; metrics paths `/metrics/cadvisor`, `/metrics`; no `/proxy/` anywhere.
  - proxy: rules and both jobs deep-equal those parsed from `origin/main`'s file (embed the expected YAML in the test as a literal copied from `86c517f3`).
- [ ] **Step 2:** `go test ./pkg/argocd/ -run TestOtelCollectorBase_KubeletRoute`: direct cases FAIL.
- [ ] **Step 3:** Wrap the rules and the two jobs' differing relabel steps in `{{- if .KubeletDirectScrape }} ... {{- else }} ... {{- end }}`. Keep the `$$` escapes. Rewrite the comments: why direct (drops `nodes/proxy`, which allows exec in any container), why proxy stays for `local`, `gcp`, `existing`.
- [ ] **Step 4:** Test passes; `go test ./pkg/argocd/...` passes.
- [ ] **Step 5: Unchanged output.** `diff <(git show origin/main:pkg/argocd/templates/values/opentelemetry-collector/base.yaml) <(NIC_DUMP_OTEL=1 go test ./pkg/argocd/ -run TestOtelCollectorBase_DumpProxy -count=1 -v | sed -n '/^---BEGIN/,/^---END/p' | sed '1d;$d')`, where `TestOtelCollectorBase_DumpProxy` is a test that `t.Log`s the proxy render between `---BEGIN`/`---END` markers only when `NIC_DUMP_OTEL=1`, so it stays quiet in CI. Expected: comment lines only. The dump test stays; Task 7 uses it.
- [ ] **Step 6: Docs.** Bootstrap `docs/architecture/contracts.md` per registries.md for the four contracts in Docs updated (Owner NIC; consumers named as in the spec's table; Since 2026-12-18). ADR-0021 records the promoted pattern (Status Accepted, citing `StorageClass`, `LonghornEnabled`, `KubeletDirectScrape`). Add the pointer to `AGENTS.md`.
- [ ] **Step 7: Commit:** `git commit -m "Render a direct kubelet scrape route when the provider supports it"`

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Slice 3: NIC: collector reads container logs
**Goal:** NIC's collector puts every container's stdout and stderr in its `logs` pipeline through the upstream `logsCollection` preset, with checkpoints, an explicit root-but-locked-down security context, control-plane tolerations, and a debug exporter that no longer reprints log bodies.
**Repos / branches:** NIC: `feat/collector-container-logs` (base: main)
**PRs:** NIC#S3 "Collect container logs with the collector's logsCollection preset" (links lgtm-pack spec + plan; PR text records the ADR-0010 deviation, the accepted node-log access on clusters without lgtm-pack, and that lgtm-pack must be on 0.3.2 or later first)
**Depends on:** Slice 1 merged and lgtm-pack 0.3.2 released
**Contracts touched:** NIC's base logs pipeline includes container logs, Loki label names on container logs (expand)
**Docs updated:** NIC: docs/architecture/contracts.md (NIC's base logs pipeline includes container logs), docs/adr/0008-otel-collector-software-pack-override-point.md, docs/helm-value-overlays.md
**Advances journeys:** 10
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| unit | `go test ./pkg/argocd/...` and `make check` | pass |
| chart render | Task 7 Step 1 commands | default: `filelog` in logs receivers after `otlp`, hostPath `/var/log/pods`, `runAsUser: 0`; preset-off overlay: no `filelog`, no `/var/log/pods` |
| kind | Task 7 Steps 2-4 | uid 0 reads a pod log; pods Ready with read-only root; collector stdout has no log bodies; `kubectl top` under 512Mi and 250m |

**Validation evidence (2026-12-21, NIC `feat/collector-container-logs`, run on the working tree before commit, stacked on `feat/collector-kubelet-route` @ `1d31ea0e` because NIC#848 is open; commits `6c259e74` (values and test), `bd5d12b2` (docs); PR NIC#849, stack #850):**
| Step | Result |
|---|---|
| unit | `go test ./pkg/argocd/... ./pkg/providers/... -count=1`: all `ok`; `make check`: exit 0, `All checks passed successfully` |
| chart render | chart 0.143.0 with the rendered base: logs receivers `[otlp, filelog]`; DaemonSet hostPaths `/var/log/pods`, `/var/lib/otelcol`, `/var/lib/docker/containers`; container `securityContext` exactly as set. With the preset-off overlay: `[otlp]` and none of those hostPaths |
| kind | pods `1/1 Running`, no `read-only file system` or `permission denied` in collector logs; debug container: pod log dirs owned `0:0`, `READ_OK`; known string counted 0 times in collector stdout, which shows only `basic` summaries (`"resource logs": 11, "log records": 12`); `kubectl top`: 23m CPU, 43Mi (limits 250m, 512Mi) |
| metric names | `otelcol_receiver_accepted_log_records_total{receiver="filelog"}` = 248; `otelcol_exporter_send_failed_log_records_total{exporter="debug"}` = 0. Plan updated to the `_total` names in Global Constraints, Task 10 and Task 16 |

**Checkpoint review:** fable-reviewer, base `1d31ea0e`, working tree. No blocking findings. C1 (minor, design choice for the user): the preset renders `start_at: end`, so on a node's first collector start (a new node, or `/var/lib/otelcol` wiped) lines written before the first poll are not collected; with a checkpoint, restarts resume and new files are read from the beginning (contrib v0.143.0 `pkg/stanza/fileconsumer/file.go:61-63`). User decision (2026-12-21): accept, documented in one sentence in ADR-0008 and the contracts.md entry; `start_at: beginning` would re-ship every existing file at the Slice 6 cutover. C2 (minor): the preset-off overlay doc implied the pre-slice posture returns, but the container stays uid 0; fixed with a sentence on overriding `runAsUser`/`runAsGroup`. Undeclared deviations: commit-at-checkpoint (row added) and the contracts entry's `Since:` lacking the spec reference (fixed). Reviewer re-rendered through chart 0.143.0: `[otlp, filelog]`, hostPath `/var/log/pods`, security context as specified, the preset's exclude matches the collector's own log path, tolerations equal Promtail's defaults.

### Task 6: Preset, checkpoints, security context, tolerations, debug verbosity
**Rating:** complex

**Files:**
- Modify: `pkg/argocd/templates/values/opentelemetry-collector/base.yaml` (`presets`, new `securityContext`, `tolerations`, `config.exporters.debug.verbosity`)
- Test: `pkg/argocd/otel_collector_test.go` (`TestOtelCollectorBase_ContainerLogs`)

**Interfaces:**
- Consumes: `renderOtelBase` (Task 3).
- Produces: values the Slice 7 fixture copies.

- [ ] **Step 1: Failing test**, table-driven over both routes, on the parsed render: `presets.logsCollection.enabled == true`, `presets.logsCollection.storeCheckpoints == true`, `securityContext` deep-equals `{runAsUser: 0, runAsGroup: 0, allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}`, `tolerations` deep-equals the two from the spec's "Data models and types", `config.exporters.debug.verbosity == "basic"`, `config.service.pipelines.logs.receivers == [otlp]` (the preset appends `filelog` at chart render time).
- [ ] **Step 2:** FAIL.
- [ ] **Step 3:** Add the keys exactly as in the spec's `base.yaml` block, each with a comment (why uid 0: files are `root:root 0640`; why explicit: the chart only adds uid 0 when the context is empty, `_pod.tpl:31-32` at chart 0.143.0).
- [ ] **Step 4:** Pass.
- [ ] **Step 5: Commit:** `git commit -m "Collect container logs with the logsCollection preset"`

### Task 7: Render the chart and run it on kind
**Rating:** routine

**Files:** none committed; evidence in the NIC PR and this plan.

- [ ] **Step 1: Chart render.** Dump the rendered base (Task 5's dump test with the logs change) to `$S/base.yaml`; write `$S/preset-off.yaml` with `presets: {logsCollection: {enabled: false}}`. `helm template opentelemetry-collector opentelemetry-collector --repo https://open-telemetry.github.io/opentelemetry-helm-charts --version 0.143.0 -n monitoring -f $S/base.yaml` then `yq` the relay ConfigMap's `service.pipelines.logs.receivers` (expect `[otlp, filelog]`) and the DaemonSet's `hostPath.path` list (expect `/var/log/pods`, `/var/lib/docker/containers`, `/var/lib/otelcol`). Repeat with `-f $S/base.yaml -f $S/preset-off.yaml`: expect `[otlp]` and none of those paths.
- [ ] **Step 2: kind.** `kind create cluster --name logs`; install the chart as in Step 1 with the rendered base. Pods Ready; `kubectl -n monitoring logs ds/opentelemetry-collector-agent | grep -i -e 'read-only file system' -e 'permission denied'` empty.
- [ ] **Step 3: uid 0 reads (Q17).** The collector image has no shell, so use a debug container: `kubectl -n monitoring debug -it <pod> --image=busybox --target=opentelemetry-collector --profile=general -- sh -c 'ls -ln /var/log/pods | head -3; f=$(find /proc/1/root/var/log/pods -name "*.log" | head -1); head -c1 "$f" >/dev/null && echo READ_OK'`. Expect `READ_OK` and the owner shown.
- [ ] **Step 4: Journey 10 (kind half).** Run a pod that prints a known string every second for a minute; `kubectl -n monitoring logs ds/opentelemetry-collector-agent --since=2m | grep -c '<known string>'` is 0 and the log shows `basic` summaries (`"resource logs"`); `kubectl top pod -n monitoring` below 512Mi and 250m.
- [ ] **Step 5: Real metric names.** From a throwaway pod, `curl -s <collector pod IP>:8888/metrics | grep -E '^otelcol_(receiver_accepted_log_records|exporter_send_failed_log_records)'` (the telemetry endpoint binds the pod IP, so a port-forward does not reach it). Record the exact names (with or without `_total`) in the plan's Evidence, and correct Task 10's test, Task 16's queries and the Global Constraints abort criteria to them before Slices 4 and 6 use them. Delete the cluster.

### Task 8: Document the contract and the overlay
**Rating:** routine

**Files:**
- Modify: `docs/adr/0008-otel-collector-software-pack-override-point.md` ("Contract Surface": container logs via `filelog` in `logs`, with `k8s.namespace.name`, `k8s.pod.name`, `k8s.container.name`; "Merge Behavior": a pack that restates `logs.receivers` drops `filelog`; NIC keeps no receiver in `logs` besides `otlp` and `filelog`, because lgtm-pack 0.3.2 pins the list while Promtail runs)
- Modify: `docs/helm-value-overlays.md` (collector overlay: preset off, with the warning that a pack depending on container logs then gets none)
- Modify: `docs/architecture/contracts.md` (entry for NIC's base logs pipeline includes container logs)

- [ ] **Step 1:** Write the three changes. **Step 2:** `make check` passes (docs are not linted; this catches accidental edits). **Step 3: Commit:** `git commit -m "Document container logs in the collector contract"`

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Slice 4: NIC migrate: aws, azure, hetzner scrape kubelets directly
**Goal:** On AWS, Azure and Hetzner the collector scrapes kubelets at the node IP with `nodes/metrics`, each provider switched only after its kubelet certificate and port 10250 are verified, and a journey test proves the route on a live cluster.
**Repos / branches:** NIC: `feat/collector-direct-scrape` (base: main, after Slices 2 and 3 merge)
**PRs:** NIC#S4 "Scrape kubelets directly on AWS, Azure and Hetzner" (links lgtm-pack spec + plan; PR body carries the release-note text in Task 11)
**Depends on:** Slice 2, Slice 3
**Contracts touched:** Collector ClusterRole rules and kubelet scrape route, per provider (migrate), Series from jobs `kubernetes-cadvisor` and `kubernetes-kubelet`, Provider capability `cluster.InfraSettings.KubeletDirectScrape`, copied to `TemplateData`
**Docs updated:** NIC: docs/architecture/contracts.md (Collector ClusterRole rules and kubelet scrape route, per provider; Series from jobs `kubernetes-cadvisor` and `kubernetes-kubelet`), docs/helm-value-overlays.md
**Advances journeys:** 5, 6
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| unit | `go test ./pkg/providers/... ./pkg/argocd/...` and `make check` | pass |
| verify AWS | Task 9 Step 1 on the reference cluster | `HTTP 200` and a `kubelet_running_pods` line, CA verified |
| verify Azure, Hetzner | `gh workflow run deployment-tests.yml -R nebari-dev/nebari-infrastructure-core --ref feat/collector-direct-scrape -f provider=azure` and `-f provider=hetzner` | both runs green, including `test_telemetry.py` |
| overlays | Task 11 Step 2 | each route overlay yields the other route's rules and jobs |
| journeys lib | `make test-journeys-lib` | pass |

**Note from the Slice 2 checkpoint:** the direct route depends on chart 0.143.0 injecting `K8S_NODE_IP` (only when `presets.kubernetesAttributes` is on in daemonset mode). No unit test pins that; `test_collector_scrapes_kubelet_metrics` is the check on a live cluster, and any collector chart bump must re-check it.

**Validation evidence (2026-12-21, NIC `feat/collector-direct-scrape`, stacked on `feat/collector-container-logs` (NIC#849); run on the working tree before commit; commits `f5260263` (providers and journeys), `665d35a9` (docs); PR NIC#851, stack #850):**
| Step | Result |
|---|---|
| unit | `go test ./pkg/providers/... ./pkg/argocd/... -count=1`: all `ok`; `make check`: exit 0, `All checks passed successfully` |
| journeys lib | `PYTHONNOUSERSITE=1 make test-journeys-lib`: `437 passed` after the checkpoint fixes; `439 passed` after the log-decoding fix (cdf648a7) (without `PYTHONNOUSERSITE=1` this machine's user-site pytest breaks the import; not this change) |
| verify AWS | Task 9 Step 1 on the reference cluster (6 nodes, Kubernetes 1.37), ServiceAccount with only `nodes/metrics` get, `--cacert` the cluster CA: `kubelet_running_pods 18`, `HTTP 200`; same token on kubelet `/pods`: `HTTP 403`. No NetworkPolicy in `monitoring`. Namespace, ClusterRole and binding deleted (0 left) |
| overlays | Task 11 Step 2: direct base + proxy overlay renders the same rules and jobs as the proxy base (whole `helm template` output identical); proxy base + direct overlay likewise for direct; the two routes' jobs differ by 22 lines, so the check is not vacuous |
| journeys on kind | Task 10: `test_telemetry.py` against chart 0.143.0 with the proxy-route base on kind: 9 passed; each journey failed as expected with its property broken (extra secrets binding, `nodes/proxy` removed, collector forced non-root) |
| verify Azure, Hetzner | `deployment-tests.yml` on `feat/collector-direct-scrape`: Hetzner run 50821927290 on 665d35a9 succeeded, all 9 `test_telemetry.py` journeys passed. Azure run 50821921900 on 665d35a9 failed before the journeys on a gateway/load balancer timeout with the collector healthy; cause not established. Azure re-run 50833508604 on cdf648a7 succeeded, all 9 journeys passed |

**Checkpoint review:** fable-reviewer, base `bd5d12b2`, working tree. C1 (major, block): `test_collector_reads_container_logs` would fail on the Slice 5 target state, where lgtm-pack 0.3.2 with Promtail on pins `logs.receivers: [otlp]` and `filelog` is defined but unused; fixed by skipping with a stated reason when the chart config has no `filelog` or a mounted override leaves it out of the logs pipeline. C2 (major, not blocking for code): existing AKS node pools may still serve kubelet certificates not signed by the cluster CA; a fresh-cluster run cannot show it; fixed with an operator note beside the overlays and in the release note. C3 (minor): the scrape-failure check read the collector's whole log; limited to the last 300 seconds. Holds up: the capability is set on each provider's single construction path, route detection reads the live chart ConfigMap and fails loudly without kubelet jobs, SubjectAccessReview errors fail the test, probe pods are restricted, deadline-bound and deleted in `finally`, and no `insecure_skip_verify` anywhere.

### Task 9: Verify the direct route before switching any provider
**Rating:** complex

**Files:** none committed.

Controller-only: the reference cluster is shared infrastructure. Ask the user before creating anything there.

- [ ] **Step 1: AWS on the reference cluster** (`KUBECONFIG=$REF_KUBECONFIG`). In a throwaway namespace `kubelet-check`, a pod on any node, image `curlimages/curl`, with a ServiceAccount bound for the test to a ClusterRole holding only `nodes/metrics` get, env `HOST_IP` from `status.hostIP`, running: `curl -sS -w '\nHTTP %{http_code}\n' --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt -H "Authorization: Bearer $(cat /var/run/secrets/kubernetes.io/serviceaccount/token)" https://$HOST_IP:10250/metrics | grep -e kubelet_running_pods -e HTTP`. Expect `HTTP 200`. A TLS error means the AWS provider stays on proxy: stop and ask. A timeout means the node security group or the #801 NetworkPolicy blocks 10250: stop and ask. Delete the namespace and the ClusterRole/binding afterwards.
- [ ] **Step 2: Azure and Hetzner** are verified by the deployment-tests runs in Validation, after Task 10 switches them; a failed run means that provider goes back to `false` in this PR.
- [ ] **Step 3:** Paste transcripts into the plan's Evidence.

### Task 10: Switch the three providers and add the journey test
**Rating:** complex

**Files:**
- Modify: `pkg/providers/cluster/aws/provider.go:1028`, `pkg/providers/cluster/azure/provider.go:440`, `pkg/providers/cluster/hetzner/provider.go:396` (`KubeletDirectScrape: true`)
- Test: the three providers' InfraSettings tests flip to `true`; `gcp`, `local`, `existing` stay `false`
- Create: `tests/user_journeys/journeys/test_telemetry.py`

**Interfaces:**
- Consumes: Task 4's field. Journey helpers in `tests/user_journeys/nebari_journeys/k8s.py`.
- Produces: `test_collector_cannot_read_secrets(cluster)`, `test_collector_node_proxy_access_matches_route(cluster)`, `test_collector_scrapes_kubelet_metrics(cluster)`, and one beyond the spec's three, `test_collector_reads_container_logs(cluster)`: the only way the Azure and Hetzner deployment-tests clusters can show that uid 0 reads `/var/log/pods` there (Q17).

- [ ] **Step 1: Failing provider tests** (table-driven: provider -> expected bool). Run: FAIL for aws, azure, hetzner.
- [ ] **Step 2:** Set the field in the three providers. Pass.
- [ ] **Step 3: Journey test.** Route is read from the live collector ConfigMap in `monitoring` (contains `/proxy/metrics` -> proxy). The subject is the collector DaemonSet's `serviceAccountName`. Secrets: SubjectAccessReview for `get` and `list` on `secrets` answers not allowed. `nodes/proxy`: not allowed on direct, allowed on proxy. Kubelet metrics: a short-lived pod in `monitoring` running as that ServiceAccount curls the route's cAdvisor URL with its token and CA; expects 200 and a `container_cpu_usage_seconds_total` line; then the collector's logs since start have no `Failed to scrape` naming `kubernetes-cadvisor` or `kubernetes-kubelet`. Container logs: from a short-lived pod curling a collector pod's `<pod IP>:8888/metrics` (the endpoint binds the pod IP, so a port-forward does not reach it; see Task 7 Step 5), `otelcol_receiver_accepted_log_records_total{receiver="filelog"}` is above 0 within 2 minutes, and its logs have no `permission denied`. Follow `test_smoke.py`'s docstring style and its polling helpers.
- [ ] **Step 4:** `make test-journeys-lib` passes; run the new file against a local kind deploy (`KUBECONFIG=<kind> make test-journeys`, proxy route) and against `$REF_KUBECONFIG` only in Slice 5.
- [ ] **Step 5: Commit:** `git commit -m "Scrape kubelets directly on AWS, Azure and Hetzner"`

### Task 11: Overlays, contracts and the release note
**Rating:** routine

**Files:**
- Modify: `docs/helm-value-overlays.md` (two collector overlays: switch to proxy, switch to direct, each replacing `clusterRole.rules` and the two jobs whole; which providers keep `nodes/proxy` and why)
- Modify: `docs/architecture/contracts.md` (route and series entries: `instance` becomes `<node IP>:10250` on the direct route; job and metric names and node labels unchanged)

- [ ] **Step 1:** Write both docs.
- [ ] **Step 2: Overlay render check.** For each overlay, `helm template` the collector chart with the rendered base for the opposite route plus the overlay; `yq` the ClusterRole and the two jobs; expect them to equal the other route's render. Paste results in the PR.
- [ ] **Step 3: Release note** in the PR body, under "Release note": move lgtm-pack to 0.3.2 or later before this NIC (0.3.1 and older ship every line twice); the collector reads container logs on every provider; routes per provider; the three overlays; node log access is new on clusters without lgtm-pack; the checkpoint folder `/var/lib/otelcol` survives reboots and uninstall.
- [ ] **Step 4: Commit:** `git commit -m "Document the collector's kubelet routes and overlays"`

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Slice 5: Reference deployment on 0.3.2 and the new NIC, Promtail still shipping
**Goal:** The reference deployment runs lgtm-pack 0.3.2 and a NIC with Slices 2-4, Promtail is still the only shipper, and the collector has no `nodes/proxy` and keeps every cAdvisor and kubelet series.
**Repos / branches:** gitops: `lgtm-pack-0.3.2-nic-logs` (base: main)
**PRs:** gitops#S5 (links the lgtm-pack spec + plan by repo and path)
**Depends on:** Slice 1, Slice 4
**Contracts touched:** Collector ClusterRole rules and kubelet scrape route, per provider (contract)
**Docs updated:** gitops: docs/RUNBOOK.md (NIC pin, regen repairs)
**Advances journeys:** 2, 5, 6
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| pin live | `kubectl -n monitoring get cm opentelemetry-collector-overrides -o jsonpath='{.data.relay\.yaml}' \| yq .service.pipelines.logs` | `receivers: [otlp]`, `exporters: [otlphttp/loki]` |
| marker once | journey 2 marker, Promtail labels | count 1; nothing under `k8s_namespace_name` |
| journey 6 | `kubectl auth can-i get nodes --subresource=proxy --as=system:serviceaccount:monitoring:<collector SA>`; same for `get secrets`, `list secrets` | `no` three times |
| journey 6 (NIC) | `KUBECONFIG=$REF_KUBECONFIG PYTEST_ADDOPTS='-k telemetry' make test-journeys` in NIC (the target passes no arguments to pytest) | pass |
| journey 5 | Mimir `count by (kubernetes_io_hostname) (rate(container_cpu_usage_seconds_total[5m]))` and `count by (kubernetes_io_hostname) (kubelet_running_pods)` before. The same after, grouped `by (node)` if the NIC commit carries NIC#854 and by `kubernetes_io_hostname` if not | same node set; Pods and Namespaces dashboards render (screenshots) |

All steps are controller-only and need the user's go-ahead before each change to the cluster.

**Status (2026-12-22):** Tasks 12 and 13 are done. Task 14 waits for NIC#848, NIC#849 and NIC#851 to merge. The rows for journeys 5 and 6 have no evidence until then.

**Validation evidence so far (2026-12-22, reference deployment, 6 nodes, lgtm-pack 0.3.2, NIC not yet upgraded):**
| Step | Result |
|---|---|
| pin live (Task 12) | App Synced and Healthy on 0.3.2. Logs pipeline in the override: `receivers: [otlp]`, `exporters: [otlphttp/loki]`. Promtail 6/6 Running, collector 6/6 |
| trial overlay (Task 13 Step 2) | Collector 6/6 Ready, 0 restarts, no `read-only file system` or `permission denied` lines. The chart config lists `filelog` in the logs receivers; the override, loaded second, pins `[otlp]`. No pod logged any `filelog` activity |
| marker once (Task 13 Step 2, with the trial overlay on) | count 1 across all streams, with Promtail labels; nothing under `k8s_namespace_name`. Repeat after Task 14 |
| trial removed (Task 13 Step 3) | Chart render byte-identical to the one before the trial. Collector 6/6 Ready, 0 restarts; `filelog`, `file_storage`, the uid 0 security context, the hostPaths and the tolerations are gone. Promtail 6/6. `/var/lib/otelcol` stays on the nodes |

**Found during Task 13, not caused by it:** Mimir was rejecting some cAdvisor series (`container_blkio_device_usage_total`, `container_memory_failures_total`) for having 31 labels against its default limit of 30. The kubelet jobs' `labelmap` copies every node label onto every series. Filed as NIC#853. Raising Mimir's limit was considered and dropped, because the number of node labels has no bound.

**Node label trial (same day, separate overlay, removed with the first):** the `labelmap` in both kubelet jobs replaced by one `node` label, on the API-server proxy route.
| Check | Before | After |
|---|---|---|
| Mimir label-limit rejections | 60 in 10 minutes | 0 after the rollout |
| `container_cpu_usage_seconds_total` series per node | 118, 54, 72, 103, 64, 71 | same six counts |
| `container_blkio_device_usage_total` series | 402 | 714 |
| `container_memory_failures_total` series | 1520 | 1928 |
| all cAdvisor series | 32123 | 32843 |

The Nodes dashboard's queries returned data for one node when run against Mimir (32 pods for CPU, 32 for memory, 6 volume claims); the dashboard itself was not opened. `kubelet_node_name` has a `node` label of its own, which becomes `exported_node`. The fix is NIC#854, stacked on NIC#851. It has not run live on the direct route. The rejections came back when the trial was removed and will continue until NIC#854 is deployed.

### Task 12: lgtm-pack 0.3.2
**Rating:** routine

**Files:** gitops `apps/pack-apps/lgtm-pack.yaml` (`targetRevision: 0.3.2`)

- [ ] **Step 1:** Change, PR, merge after go-ahead. **Step 2:** App Synced and Healthy; the pin row of Validation holds; Promtail pods Running on every node.

### Task 13: Pre-cutover trial overlay
**Rating:** complex

**Files:** gitops `apps/values/opentelemetry-collector/overlays/zz-trial-logs.yaml` (added, then deleted in this task)

- [ ] **Step 1:** Overlay with the Slice 3 `presets.logsCollection`, `securityContext` and `tolerations` blocks copied from NIC `main`. Merge after go-ahead.
- [ ] **Step 2:** Collector pods Ready; no `read-only file system` or `permission denied` in their logs; `filelog` defined in the effective config and absent from the logs pipeline (pin). Marker once (journey 2) with Promtail labels.
- [ ] **Step 3:** Delete the overlay (PR, merge). Collector back to its previous config.

### Task 14: NIC upgrade with `--regen-apps`
**Rating:** complex

**Files:** gitops `apps/values/opentelemetry-collector/base.yaml` and the other NIC-written files (by `nic deploy --regen-apps`, not by hand); the RUNBOOK's regen repairs; `docs/RUNBOOK.md` NIC pin

- [ ] **Step 1:** Choose the NIC commit: NIC `main` with Slices 2-4 if #801 has merged, otherwise the #801 branch rebased on that `main` (Q6). Record the commit, and whether it carries NIC#854: that decides the label in the journey 5 query, and without it Mimir keeps rejecting some cAdvisor series (NIC#853).
- [ ] **Step 2:** Baseline journey 5 queries and dashboard screenshots.
- [ ] **Step 3:** Build `nic` at that commit and run the RUNBOOK's deploy procedure with `--regen-apps`, then its documented repairs. Commit, PR, merge after go-ahead.
- [ ] **Step 4:** Run every Validation row. Update the RUNBOOK's NIC pin and the regen note.

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Slice 6: Reference deployment cutover: Promtail off
**Goal:** The reference deployment ships container logs only through NIC's collector, measured against written abort criteria, with a one-line rollback.
**Repos / branches:** gitops: `promtail-cutover` (base: main)
**PRs:** gitops#S6-a "Cutover runbook" (Task 15), gitops#S6-b "Turn Promtail off" (Task 16). One repo, two PRs on purpose: the abort criteria must be on `main` before the change they govern.
**Depends on:** Slice 5
**Contracts touched:** Chart values `promtail.*` and `rbac.promtail.create`, and the Promtail objects they produce (migrate), Loki label names on container logs (migrate), The reference deployment "OTLP endpoint" row
**Docs updated:** gitops: docs/architecture/contracts.md ("OTLP endpoint" row), docs/RUNBOOK.md (Promtail mention, Loki query, cutover abort criteria and rollback)
**Advances journeys:** 2, 3, 4, 10
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| no Promtail | `kubectl get ds -A \| grep -i promtail` | nothing |
| journey 2 | marker pod, `{k8s_namespace_name="default"} \|= "<uuid>"` | count 1 |
| journey 3 | counter pod writing `n` each second; `kubectl -n monitoring rollout restart ds/opentelemetry-collector-agent`; then an lgtm-pack sync (rollout hook) | every `n` from start to end present, no gaps |
| journey 4 | `{k8s_namespace_name="x", k8s_pod_name="y", k8s_container_name="z"}` for a known pod | that container's lines |
| journey 10 | collector logs and `kubectl top pod -n monitoring` | no log bodies; under 512Mi and 250m |
| abort criteria | Task 16 Step 3 queries over 60 minutes | none met |

### Task 15: Write the cutover procedure before the cutover
**Rating:** routine

**Files:** gitops `docs/RUNBOOK.md` (cutover section: the three abort criteria verbatim from Global Constraints, the rollback `promtail.enabled: true`, then `ingestion_rate_mb` or `include_file_path` as follow-ups; Loki query examples with the new labels; Promtail removed from the expected-pods line), `docs/architecture/contracts.md` ("OTLP endpoint" row Shape gains: the collector also ships container logs from the NIC commit in Slice 5, and lgtm-pack 0.5.0 depends on it)

- [ ] **Step 1:** Write, PR, merge.

### Task 16: Cut over and measure
**Rating:** complex

**Files:** gitops `apps/pack-values/lgtm-pack.yaml` (`promtail: {enabled: false}` with a comment: keep through 0.5.0 so a rollback to 0.3.2 or 0.4.0 does not bring Promtail back; remove in a later cleanup)

- [ ] **Step 0: Stored offsets (read-only):** list `/var/lib/otelcol` on every node. Any offset file there means the collector read files before the override pinned it, so the cutover ships the log lines still on that node once more (Slice 7, "Found during Task 18"). Every node empty: go on. Any node not empty: stop and ask before the cutover.
- [ ] **Step 1: Baseline (30 min before):** Loki received bytes rate, `sum by (reason) (increase(loki_discarded_samples_total[30m]))`, `otelcol_exporter_send_failed_log_records_total`, collector memory per pod against 512Mi. Start the journey 3 counter pod.
- [ ] **Step 2:** Merge after go-ahead. Promtail pruned; override exporters-only; rollout hook restarts the collector.
- [ ] **Step 3:** Every 10 minutes for 60 minutes, the same queries. Any abort criterion met: set `promtail.enabled: true`, merge, record what was seen, stop the slice and ask.
- [ ] **Step 4:** Run the Validation rows and paste evidence (Loki bytes before and after included).

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Slice 7: lgtm-pack CI and Tilt run NIC's real collector from a pinned fixture
**Goal:** lgtm-pack's cluster test and local development run NIC's actual collector values from one pinned NIC commit, and CI proves a marker line reaches Loki once.
**Repos / branches:** lgtm-pack: `ci/nic-collector-fixture` (base: main)
**PRs:** lgtm-pack#S7 "Test against NIC's collector values from a pinned NIC commit"
**Depends on:** Slice 3
**Contracts touched:** NIC's collector values rendered for one provider, and the collector chart version NIC pins, both from one pinned NIC commit
**Docs updated:** lgtm-pack: docs/architecture/contracts.md (NIC's collector values rendered for one provider, and the collector chart version NIC pins, both from one pinned NIC commit), docs/src/content/docs/local-development.md
**Advances journeys:** 2
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| regenerate | `scripts/regenerate-nic-collector-fixture.sh <pinned ref> && git diff --exit-code dev/nic-collector` | no diff |
| render | `bash chart/tests/assert-rendering.sh` | pass |
| CI | `test.yaml` on the PR, both Mimir modes | green, including the new marker and own-logs steps |
| Tilt | `make up`, then the local-development doc's log query | collector Ready in `monitoring`; query returns lines |

**Validation evidence (2026-12-22, working tree on `main` 7b5c125, NIC pinned at `bd5d12b2`, the head of NIC#849):**
| Step | Result |
|---|---|
| regenerate | Script run twice at the pin: no difference. Bad argument, unknown ref and render failure each stop with a message and leave the files alone |
| render | `assert-rendering.sh` and both `helm lint` commands pass; `go vet` and `go test` in `scripts/render-nic-values` pass |
| CI | Not run on GitHub yet. Every step of the `test` job run in order on kind, monolithic mode: all passed, about 5 minutes. Promtail on: marker counted 1 under `namespace`, 0 under `k8s_namespace_name`. Promtail off: second marker counted 1 under `k8s_namespace_name`, 0 under `namespace`. Collector's own logs: 0. The checks failed as intended for a wrong marker, for both shippers on, for the collector's own logs included, and for query errors. Distributed mode and k3d wait for the PR |
| Tilt | `tilt ci` from a clean k3d cluster: exit 0, collector 1/1 Ready with the override in effect, `{namespace="default"}` returned lines through Grafana's Loki data source; with Promtail off, `{k8s_namespace_name="default"}` did. Two things that predate this slice got in the way: `make up` never starts Tilt, because its `pgrep -f "tilt up"` matches its own shell, and Grafana needs an OIDC Secret nothing creates locally. Tilt was started directly and a dummy Secret was made. Both are fixed in this slice's PR, as their own commit; after that, `make up` on a clean machine started Tilt, Grafana was 3/3 Ready with no Secret, the collector 1/1 Ready, and `{namespace="default"}` returned lines. A second `make up` reported Tilt as running |

**CI on the PR (2026-12-22, commit `ebd70c6`, run 51154384830):** green in both Mimir modes on k3d. In each, the first marker counted 1 under `namespace` and 0 under `k8s_namespace_name`, the second 1 under `k8s_namespace_name` and 0 under `namespace`, and the collector's own logs 0.

**Re-pinned (2026-12-23):** NIC#849 merged as `084967e9`, and the fixture is regenerated from it. Only the commit id changed; the values are the same.

**Found during Task 18:** when `promtail.enabled` goes to `false`, the collector ships old lines again if its `filelog` receiver has stored offsets, because it then ignores `start_at: end` and reads files it does not know from the beginning. Tested on kind with chart 0.143.0:
| Collector history before the pin is removed | Old line shipped again |
|---|---|
| Pinned since its first start (no offsets stored) | no |
| Ran without the pin first | yes, once |
| Ran without the pin first, `/var/lib/otelcol` cleared before the pin is removed | no |

This reaches any cluster whose collector starts before lgtm-pack is installed, which is the usual order.

### Task 17: Fixture and its regenerate script
**Rating:** routine

**Files:**
- Create: `scripts/render-nic-values/main.go` (+ `go.mod`), `scripts/regenerate-nic-collector-fixture.sh`, `dev/nic-collector/values-local.yaml`, `dev/nic-collector/source.env`

**Interfaces:**
- Produces: `dev/nic-collector/source.env` with `NIC_REF=<full sha>` and `COLLECTOR_CHART_VERSION=<targetRevision>`; `dev/nic-collector/values-local.yaml` with a generated-file header naming the script and ref. Tasks 18, 19 and 20 read them.

- [ ] **Step 1:** `main.go`: reads a template on stdin, renders it with `text/template` and option `missingkey=error` over `map[string]any{"KubeletDirectScrape": false}`, writes stdout. A template that names any other field or a NIC-only function fails loudly: then extend the map on purpose. (NIC has no render command; spec leaves the method to the builder.)
- [ ] **Step 2:** The script: arg `<nic-ref>` (sha or tag); `git -C "${NIC_DIR:-../nebari-infrastructure-core}" rev-parse` it; `git show <ref>:pkg/argocd/templates/values/opentelemetry-collector/base.yaml | go -C scripts/render-nic-values run .` (the program has its own `go.mod`, and the repo root has none); collector chart version from `<ref>:pkg/argocd/templates/apps/opentelemetry-collector.yaml` `targetRevision`; writes both files.
- [ ] **Step 3:** Run it at the NIC `main` commit that contains Slice 3. Check: `yq .presets.logsCollection.enabled dev/nic-collector/values-local.yaml` is `true`; `grep nodes/proxy` finds the proxy route (local).
- [ ] **Step 4: Commit:** `git commit -m "Add a pinned fixture of NIC's collector values"`

### Task 18: CI installs the real collector
**Rating:** routine

**Files:** Modify `.github/workflows/test.yaml:30-63` (stub step replaced), new steps after "Verify rollout Job ran successfully"

- [ ] **Step 1:** Replace the stub with `source dev/nic-collector/source.env; helm install opentelemetry-collector opentelemetry-collector --repo https://open-telemetry.github.io/opentelemetry-helm-charts --version "$COLLECTOR_CHART_VERSION" -n monitoring --create-namespace -f dev/nic-collector/values-local.yaml --wait`. The "rolled by the post-install Job" step stays.
- [ ] **Step 2: Marker step** (chart default, Promtail on): marker pod; after 30s, Loki `count_over_time({namespace="default"} |= "$M" [10m])` sums to 1; `{k8s_namespace_name="default"} |= "$M"` empty.
- [ ] **Step 3: Collector-shipped step:** `helm upgrade lgtm-pack chart --reuse-values --set promtail.enabled=false --timeout 10m`; a second marker pod (`marker2`, new UUID) counts 1 under `k8s_namespace_name`, nothing under `namespace`.
- [ ] **Step 4: Own logs excluded (Review Focus 4):** `count_over_time({k8s_container_name="opentelemetry-collector"}[10m])` returns no series.
- [ ] **Step 5:** Push; both matrix jobs green. **Commit:** `git commit -m "Run NIC's collector in the cluster test and check a marker line reaches Loki once"`

### Task 19: Tilt deploys the same collector
**Rating:** routine

**Files:** Modify `Tiltfile`, `docs/src/content/docs/local-development.md` (collector in `monitoring`, from the fixture; how to regenerate)

- [ ] **Step 1:** In the Tiltfile, read `dev/nic-collector/source.env`, `k8s_yaml` a `monitoring` Namespace and `local('helm template opentelemetry-collector opentelemetry-collector --repo https://open-telemetry.github.io/opentelemetry-helm-charts --version <v> -n monitoring -f dev/nic-collector/values-local.yaml')`, and a `k8s_resource('opentelemetry-collector-agent', labels=['collector'])`.
- [ ] **Step 2:** `make up`; collector Ready; Grafana Explore shows container logs.
- [ ] **Step 3: Commit:** `git commit -m "Run NIC's collector under Tilt"`

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Slice 8: lgtm-pack 0.5.0: Promtail removed behind a pre-upgrade check
**Goal:** lgtm-pack 0.5.0 ships no Promtail, refuses to upgrade onto a collector that does not read container logs, owns the Loki index-label list, and documents the upgrade.
**Repos / branches:** lgtm-pack: `feat/lgtm-0.5.0` (base: main)
**PRs:** lgtm-pack#S8 "Remove Promtail; NIC's collector ships container logs (0.5.0)". Over the 400-line guide on purpose: the release workflow fires on any `chart/Chart.yaml` change on `main`, so the removal, its docs and the version must merge together. Each task is its own commit for review.
**Depends on:** Slice 4, Slice 6, Slice 7, lgtm-pack#60 released as 0.4.0, and a tagged NIC release carrying Slices 3 and 4
**Contracts touched:** Chart values `promtail.*` and `rbac.promtail.create`, and the Promtail objects they produce (contract), Loki label names on container logs (contract), Chart value `loki.loki.limits_config.otlp_config.resource_attributes`: which OTLP resource attributes become Loki index labels, Content of `relay.yaml`: which pipeline keys the override sets, Chart value `otelCollectorOverrides.requireContainerLogs`, Helm install notes (`NOTES.txt`)
**Docs updated:** lgtm-pack: docs/architecture/contracts.md (Chart value `loki.loki.limits_config.otlp_config.resource_attributes`: which OTLP resource attributes become Loki index labels; Chart value `otelCollectorOverrides.requireContainerLogs`; Helm install notes (`NOTES.txt`); Loki label names on container logs; Content of `relay.yaml`: which pipeline keys the override sets; Chart value `promtail.enabled` marked removed), docs/architecture/patterns.md, docs/src/content/docs/{deployment,otel-collector,index,architecture,configuration,getting-started,local-development}.md
**Advances journeys:** 4, 7, 9, 11
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| render | `helm dependency update chart && bash chart/tests/assert-rendering.sh` | pass |
| lint | both `helm lint` commands from Slice 1 | pass |
| no Promtail left | `grep -rn -i promtail chart/Chart.yaml chart/values.yaml chart/templates chart/tests docs/src dev examples Tiltfile README.md .github` | only the upgrade docs' removed-keys list and the render test's absence assertions |
| CI | `test.yaml` on the PR | green, including the upgrade-stop steps |
| Argo CD PreSync | Task 25 Step 6 | sync stopped in PreSync; Promtail still Running |
| Loki labels (k3d) | Task 23 Step 5 | `logcli series` identical before and after |
| journey 9 | follow `deployment.md` "Upgrading from 0.4.0 or earlier" on k3d from 0.3.1, with the 0.4.0 steps for 0.3.2 or earlier first | logs flow, no Promtail; transcript |
| journey 11 | apply the bring-your-own collector config from `otel-collector.md` on a plain k3d | marker in Loki |
| journey 4 docs | `grep -n 'k8s_namespace_name' docs/src/content/docs/deployment.md docs/src/content/docs/otel-collector.md` | the filter query is in both |
| docs | `make docs-build && make docs-check-links` | pass |

### Task 20: Pin the NIC release
**Rating:** routine

**Files:** `dev/nic-collector/*` (regenerated), `chart/templates/_helpers.tpl` (new define)

**Interfaces:**
- Produces: `{{ include "nebari-lgtm-pack.required-nic-version" . }}` returning the NIC tag (for example `v0.20.0`), used by Task 22's message and Task 26's docs.

- [ ] **Step 1:** `scripts/regenerate-nic-collector-fixture.sh <NIC tag>`; read the diff.
- [ ] **Step 2:** Add the define with the tag and a comment: bump with the fixture.
- [ ] **Step 3: Commit:** `git commit -m "Pin NIC <tag> for container logs"`

### Task 21: Remove Promtail
**Rating:** routine

**Files:**
- Modify: `chart/Chart.yaml` (version `0.5.0`; promtail dependency removed), `chart/Chart.lock` (regenerated)
- Modify: `chart/values.yaml:96-108` (RBAC comment and `rbac.promtail` removed; `rbac.defaultsLoaded` and its guard stay), `:594-610` (Promtail block removed)
- Delete: `chart/templates/promtail-rbac.yaml`
- Modify: `chart/templates/otel-collector-config-patch.yaml` (pin removed; header comment back to exporters-only)
- Test: `chart/tests/assert-rendering.sh` (Slice 1's switch cases, the Promtail binding assertion and `rbac.promtail.create` in NO_RBAC removed; new assertions below)

- [ ] **Step 1: Failing assertions:** for DEFAULT_OUT and DIST_OUT, `promtail_objects` empty and every pipeline's keys are exactly `exporters` (Q42, 0.5.0 half); LEFTOVER_OUT with `--set promtail.enabled=true --set rbac.promtail.create=true --set promtail.rbac.create=true` renders without error and with no Promtail objects. The existing `indirect_readers` check already fails on `nodes/proxy` (journey 7).
- [ ] **Step 2:** FAIL. **Step 3:** Remove as listed; `helm dependency update chart`. **Step 4:** Pass.
- [ ] **Step 5: Commit:** `git commit -m "Remove Promtail"`

### Task 22: Pre-install and pre-upgrade check
**Rating:** complex

**Files:**
- Modify: `chart/templates/otel-collector-config-patch.yaml` (new ServiceAccount, Role, RoleBinding, Job named `<fullname>-otel-check`)
- Modify: `chart/values.yaml` (`otelCollectorOverrides.requireContainerLogs: true` with comment)
- Test: `chart/tests/assert-rendering.sh`

**Interfaces:**
- Consumes: `nebari-lgtm-pack.required-nic-version` (Task 20).
- Produces: Job `<fullname>-otel-check`, label `app.kubernetes.io/component: otel-check`; failure text that CI greps: `does not mount /var/log/pods` and `not found after 5m`, both followed by `otelCollectorOverrides.requireContainerLogs: false`.

Rendered when `and .Values.otelCollectorOverrides.enabled (ne (toString .Values.otelCollectorOverrides.requireContainerLogs) "false")`. Hooks `pre-install,pre-upgrade`; ServiceAccount, Role, RoleBinding weight `-10`, Job weight `-5`; delete policy `before-hook-creation,hook-succeeded` (a failed Job stays for `kubectl logs`). Role: one rule, `apps` `daemonsets`, `resourceNames: [<daemonSetName>]`, verbs `[get]`. Job: `backoffLimit: 0`, `restartPolicy: Never`, image and pull policy as the rollout Job. Script: the rollout Job's 60 x 5s wait loop on `kubectl get daemonset`; then `kubectl -n "$NS" get daemonset "$DS" -o jsonpath='{range .spec.template.spec.volumes[*]}{.hostPath.path}{"\n"}{end}' | grep -qx /var/log/pods`. Messages (exact):

```text
lgtm-pack: DaemonSet $NS/$DS does not mount /var/log/pods, so after this upgrade no container logs would reach Loki. Upgrade Nebari Infrastructure Core to <required-nic-version> or later, which collects container logs, or set otelCollectorOverrides.requireContainerLogs: false if another collector ships them.
lgtm-pack: DaemonSet $NS/$DS not found after 5m. Container logs reach Loki only through NIC's collector, which Nebari Infrastructure Core <required-nic-version> or later deploys. Set otelCollectorOverrides.requireContainerLogs: false if another collector ships them.
```

- [ ] **Step 1: Failing assertions:** check Job present in DEFAULT_OUT, with `--set otelCollectorOverrides.requireContainerLogs=null`; absent with `=false`, with `--set-string ...=false` (Review Focus 1), and with `otelCollectorOverrides.enabled=false`; its hook annotation is `pre-install,pre-upgrade`; Role rules equal exactly one `get` on `daemonsets` with `resourceNames` `[opentelemetry-collector-agent]`; with `--set otelCollectorOverrides.namespace=obs --set otelCollectorOverrides.daemonSetName=my-agent`, the Role's `resourceNames`, the Role, Job and ServiceAccount namespaces, and the script's `NS`/`DS` follow (Review Focus 3). Extend the write-verb exception list only if needed (it should not be: the Role has only `get`).
- [ ] **Step 2:** FAIL. **Step 3:** Implement. **Step 4:** Pass.
- [ ] **Step 5: Commit:** `git commit -m "Refuse to upgrade onto a collector that does not read container logs"`

### Task 23: Loki index labels owned by the chart
**Rating:** routine

**Files:** Modify `chart/values.yaml` (under `loki.loki`: `limits_config.otlp_config.resource_attributes` exactly as the spec's block for this release, comment citing `pkg/loghttp/push/otlp_config.go:56-75` at Loki `v3.7.11` and "re-copy when the Loki subchart is bumped"); Test `chart/tests/assert-rendering.sh`

- [ ] **Step 1: Failing assertion:** from the rendered Loki config (`select(.kind == "ConfigMap" and .metadata.name == "loki") | .data."config.yaml"`), `.limits_config.otlp_config.resource_attributes.ignore_defaults == true` and the single `index_label` entry's attributes joined with `,` equal the 18 names in the spec's order. Same with `--set loki.loki.limits_config.retention_period=744h` (other keys kept). With a user list (`--set 'loki.loki.limits_config.otlp_config.resource_attributes.attributes_config[0].action=index_label' --set 'loki.loki.limits_config.otlp_config.resource_attributes.attributes_config[0].attributes[0]=k8s.namespace.name'`) the rendered list is the user's one entry (Review Focus 5).
- [ ] **Step 2:** FAIL. **Step 3:** Add the values. **Step 4:** Pass.
- [ ] **Step 5 (narrated):** on k3d with 0.4.0 and then this chart, push one OTLP log with every attribute set; `logcli series '{}'` output identical before and after.
- [ ] **Step 6: Commit:** `git commit -m "Name Loki's OTLP index labels in the chart"`

### Task 24: Install notes without the override
**Rating:** routine

**Files:** Create `chart/templates/NOTES.txt`; Test `chart/tests/assert-rendering.sh`

- [ ] **Step 1: Failing assertion:** `helm install test "$CHART" --dry-run=client --set nebariapp.enabled=false --set otelCollectorOverrides.enabled=false` output contains `ships no container log collector`; the default dry-run output does not.
- [ ] **Step 2:** FAIL. **Step 3:** NOTES: when `not .Values.otelCollectorOverrides.enabled`: "This chart ships no container log collector. Send logs to http://<release>-loki.<namespace>:3100/otlp with your own OpenTelemetry collector: see the otel-collector page of the lgtm-pack docs, section Bring your own collector." (endpoint rendered from `.Release`). **Step 4:** Pass.
- [ ] **Step 5: Commit:** `git commit -m "Say in the install notes when no collector ships logs"`

### Task 25: CI proves the check stops an upgrade
**Rating:** complex

**Files:** Modify `.github/workflows/test.yaml` (new steps after Slice 7's marker steps; matrix `monolithic` only for the upgrade-stop steps)

- [ ] **Step 1:** Re-install from the published 0.4.0 (not 0.3.2: Step 2 uses `--reuse-values`, which lgtm-pack#60 rules out when upgrading from 0.3.2 or earlier): `helm repo add nebari https://raw.githubusercontent.com/nebari-dev/helm-repository/gh-pages/`; install `nebari/nebari-lgtm-pack --version 0.4.0` as release `old` in namespace `upgrade` with `otelCollectorOverrides.daemonSetName=stub-no-logs`, after applying a pause-image DaemonSet `stub-no-logs` in `monitoring` (the old stub YAML, renamed). Note the override ConfigMap name is fixed, so this release must run after the main release is uninstalled; order the steps that way.
- [ ] **Step 2:** `helm upgrade old chart -n upgrade --reuse-values --timeout 10m` fails; `kubectl -n monitoring logs job/old-nebari-lgtm-pack-otel-check` contains `does not mount /var/log/pods`; `kubectl -n upgrade get ds old-promtail` still exists.
- [ ] **Step 3:** Same with `--set otelCollectorOverrides.daemonSetName=missing-ds`: fails after the wait with `not found after 5m`.
- [ ] **Step 4:** With `--set otelCollectorOverrides.requireContainerLogs=false`: succeeds. Then against the real collector (`daemonSetName=opentelemetry-collector-agent`, no opt-out): succeeds and Promtail is gone.
- [ ] **Step 5:** Push; green. **Commit:** `git commit -m "Test that the pre-upgrade check stops an upgrade"`
- [ ] **Step 6 (narrated, Design Risks "A failed pre-upgrade hook leaves Promtail running under Argo CD"):** on k3d with Argo CD installed, an Application on 0.4.0 from the chart repo, then pointed at this branch's `chart` path, against `stub-no-logs`: the sync fails in PreSync and `old-promtail` pods stay Running. Paste the Argo CD sync status.

### Task 26: Documentation for 0.5.0
**Rating:** routine

**Files:** `docs/src/content/docs/deployment.md` ("Upgrading from 0.4.0 or earlier", beside the 0.3.2 section from lgtm-pack#60: required NIC version from Task 20, move to 0.3.2 or later before that NIC, the label mapping table `namespace -> k8s_namespace_name`, `pod -> k8s_pod_name`, `container -> k8s_container_name`, `service_name`, `app`, `job` with what each becomes, removed keys `promtail.*` and `rbac.promtail.create`, the check and its opt-out, the `monitoring`-namespace-missing error, a filter query, and the one-time repeat: where the collector ran before lgtm-pack was installed, lines still in the nodes' log files are shipped once more after the upgrade, under the new labels; nothing clears the stored offsets automatically, and the page says how to check `/var/lib/otelcol` first); `otel-collector.md` (container log path, the check, bring-your-own collector with a complete `filelog` to `otlphttp` config, checkpoint folder `/var/lib/otelcol` survives reboots and uninstall, the override rule and connector-fed pipelines with the spec's routing example marked "not built"); `index.md:37`, `architecture.md:20-46`, `configuration.md:18,40-51,179`, `getting-started.md:52,110-115`, `local-development.md:44,79-80` (Promtail removed, new labels); `docs/architecture/contracts.md`, `docs/architecture/patterns.md` (override rule entry: back to exporters only)

- [ ] **Step 1:** Write. **Step 2:** Journey 9 and 11 walks on k3d per Validation; fix the docs where a step does not work as written. **Step 3:** `make docs-build && make docs-check-links`. **Step 4: Commit:** `git commit -m "Document the 0.5.0 upgrade and bring-your-own collectors"`

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Slice 9: Reference deployment on 0.5.0
**Goal:** The reference deployment runs lgtm-pack 0.5.0 with no Promtail, the check passed, and every journey holds on the live cluster.
**Repos / branches:** gitops: `lgtm-pack-0.5.0` (base: main)
**PRs:** gitops#S9
**Depends on:** Slice 8
**Contracts touched:** none
**Docs updated:** gitops: docs/RUNBOOK.md (lgtm-pack version)
**Advances journeys:** 1, 2, 3, 4, 5, 6, 10
**Validation:**
| Step | Command / action | Expected |
|---|---|---|
| check hook | Argo CD sync result and `kubectl -n monitoring get events \| grep otel-check` | PreSync hook succeeded |
| journey 1 | `sum by (k8s_namespace_name) (count_over_time({k8s_namespace_name=~".+"}[5m]))` vs `kubectl get pods -A --field-selector=status.phase=Running -o jsonpath='{..metadata.namespace}' \| tr ' ' '\n' \| sort -u`; `kubectl get ds -A` | every namespace listed; no Promtail |
| journeys 2-6, 10 | the Slice 5 and Slice 6 rows again | same results |

### Task 27: Move to 0.5.0
**Rating:** routine

**Files:** gitops `apps/pack-apps/lgtm-pack.yaml` (`targetRevision: 0.5.0`); `apps/pack-values/lgtm-pack.yaml` keeps `promtail.enabled: false`; `docs/RUNBOOK.md`

- [ ] **Step 1:** If the deployment is still on 0.3.2, do the operator steps in `deployment.md` "Upgrading from 0.3.2 or earlier" first (from lgtm-pack#60: flush Tempo, back up Grafana's database if it is persistent). Then change, PR, merge after go-ahead. **Step 2:** Run every Validation row; paste evidence into the Journeys table's Evidence column for 1-6 and 10.

**Checkpoint (controller, after the last task; implementers ignore):** run validation, paste evidence, open PR(s), STOP for go-ahead.

## Deviations
| Slice | Task | Spec or plan said | What was built | Reason | User approved |
|---|---|---|---|---|---|
| 1 | 1 | Templates read `promtail.enabled` with `ne .Values.promtail.enabled false` | Helper `nebari-lgtm-pack.promtail-enabled`: true unless the value is the bool `false`; both templates include it | Go templates' `ne` refuses to compare a string with a bool ("incompatible types for comparison"), so the literal expression broke rendering for `--set-string promtail.enabled=false` (a missing or null value renders fine). Global Constraints line 33, Task 1 Step 3 and the spec's wording still name the literal expression; this row supersedes them. Behavior is the one the spec and Review Focus 2 require; no contract change | yes (2026-12-21) |
| 1 | 2 | Step 1: render both charts, then `sed -E 's/0\.3\.[12]/X/g'` the output | Plan command rewritten: copy the chart, set its version to 0.3.1, render, no `sed` | Mimir's `checksum/config` hashes a ConfigMap carrying the chart version label, so the `sed` left a second changed line; controller reproduced both diffs. Journey 8 already excepts version labels | yes (2026-12-21) |
| 1 | 2 | Steps 2-5 on k3d | Run on kind (cluster `pin`, own kubeconfig) | k3d is not installed here; kind is. Same chart and collector checks | yes (2026-12-21) |
| 1 | 1 | Task 1 Step 1 test block verbatim | One comment line added above the `STR_OUT` render saying Helm's non-bool warning is expected | Task review finding: the warning looked like a failure in test output | yes (2026-12-21) |
| 2 | 5 | NIC ADR `docs/adr/0021-provider-differences-reach-templates-as-infrasettings.md` | `docs/adr/0026-provider-differences-reach-templates-as-infrasettings.md` | Open NIC PRs #749, #764, #781, #805 and #811 already hold ADR numbers 0021 to 0025; 0026 is the next free number. Same content and status; the plan's other "ADR-0021" mentions mean this ADR | yes (2026-12-21) |
| 2 | 5 | Step 5: `go test ... -run TestOtelCollectorBase_DumpProxy -v` | `NIC_DUMP_OTEL=1 go test ... -count=1 -v` (plan command corrected) | Without the variable the dump test skips, so the diff compared `main`'s file against empty input | yes (2026-12-21) |
| 2 | 5 | Step 5: the dump test `t.Log`s the proxy render | Prints it to stdout with `fmt.Print` | `t.Log` prefixes every line, which would make the diff against `main`'s file meaningless; reason stated in the test's doc comment | yes (2026-12-21) |
| 2 | 5 | Step 6: add a pointer line to `AGENTS.md` | Pointer line added, and the existing "Cluster-shaped capabilities flow through `InfraSettings`" bullet also lists `LonghornEnabled`, `KubeletDirectScrape` and links ADR-0026 | Task review finding: AGENTS.md already stated the promoted pattern, so the ADR is linked from the rule rather than duplicated | yes (2026-12-21) |
| 2 | 3-5 | One commit per task | Committed at the slice checkpoint, per the user's rule to ask before every commit | Same ruling as Slice 1 | yes (2026-12-21) |
| 3 | - | Slice 3 base: `main` | Stacked on `feat/collector-kubelet-route` (NIC#848) | NIC#848 is open and Task 6's test uses `renderOtelBase` from Slice 2; the Stacked slices rule applies | yes (2026-12-21) |
| 3 | 7 | Metric names `otelcol_receiver_accepted_log_records`, `otelcol_exporter_send_failed_log_records` (Global Constraints abort criteria, spec Q46, Tasks 10 and 16) | `..._total` forms, as the collector's `:8888` endpoint exposes them | Read from a live collector 0.143.0 on kind (Task 7 Step 5); the spec's abort criteria are unchanged in meaning | yes (2026-12-21) |
| 3 | 7 | Task 7 commands: `kubectl debug -it`, port-forward to `:8888`, `kubectl top` on bare kind | Debug container run non-interactively with its logs read, listing `/proc/1/root/var/log/pods`; `:8888` curled from a throwaway pod (the endpoint binds the pod IP); metrics-server installed with `--kubelet-insecure-tls` on the throwaway cluster | `-it` printed nothing without a TTY; port-forward cannot reach a pod-IP bind; bare kind has no metrics-server. Plan Step 5 text corrected | yes (2026-12-21) |
| 3 | 7, 8 | Tasks run one at a time | Task 8 (docs) ran in parallel with Task 7 (evidence only, no file edits) | No shared files; Task 7 tested the same code either way | yes (2026-12-21) |
| 3 | 6-8 | One commit per task | Committed at the slice checkpoint, per the user's rule to ask before every commit | Same ruling as Slices 1 and 2 | yes (2026-12-21) |
| 4 | - | Slice 4 base: `main`, after Slices 2 and 3 merge | Stacked on `feat/collector-container-logs` (NIC#849) | NIC#848 and #849 are open; the Stacked slices rule applies | yes (2026-12-21) |
| 4 | 10 | Container logs read from `:8888/metrics` by port-forward | Curled from a probe pod at the collector pod IP | The telemetry endpoint binds the pod IP; same finding as Task 7 | yes (2026-12-21) |
| 4 | 10 | Files: `test_telemetry.py`, helpers in `nebari_journeys/k8s.py` | Also `nebari_journeys/telemetry.py`, `tests_lib/test_telemetry.py`, apps and authorization clients on `Cluster` | The helpers carry their own lib tests; `k8s.py` is unchanged | yes (2026-12-21) |
| 4 | 10 | Secrets SubjectAccessReview for `get` and `list` | Also `watch`, each at cluster scope and in `monitoring` | Stricter: catches watch grants and RoleBindings in `monitoring` | yes (2026-12-21) |
| 4 | 10 | One cross-provider table test | Each provider's own InfraSettings test is table-driven; aws, azure, hetzner expect true, gcp, local, existing false | Each provider package owns its test; no package sees all six | yes (2026-12-21) |
| 4 | 10 | Container logs journey always asserts | Skips, with the reason, when `filelog` is undefined or a mounted override leaves it out of the logs pipeline | Checkpoint C1: Slice 5's designed state (lgtm-pack 0.3.2 with Promtail on) has `filelog` unused | yes (2026-12-21) |
| 4 | 11 | Overlays replace `clusterRole.rules` and the two kubelet jobs | Each overlay restates all three scrape jobs, `kubernetes-pods` included | Lists replace in Helm values; leaving it out would silently stop pod scraping | yes (2026-12-21) |
| 4 | 10, 11 | One commit per task | Committed at the slice checkpoint | Same ruling as Slices 1 to 3 | yes (2026-12-21) |
| 5 | - | One gitops PR for the slice | One per change to the cluster: 0.3.2, the logs trial, the node label trial, removing both trials | Each change needed its own go-ahead and its own check | yes (2026-12-22) |
| 5 | 13 | Trial blocks copied from NIC `main` | Copied from NIC#849 (`bd5d12b2`) | `main` does not carry Slice 3 yet | yes (2026-12-22) |
| 5 | 13 | `filelog` idle, shown by the effective config | Shown by the two config files in load order and by the pods' logs | The collector's own metrics do not reach Mimir | yes (2026-12-22) |
| 5 | 13 | No node label work | Trial overlay for the `node` label, NIC#853 and its fix NIC#854 | Mimir rejected cAdvisor series; the fix had to be tested before the issue was filed. Changes the series contract: the node's own labels leave the series | yes (2026-12-22) |
| 5 | 14 | Journey 5 query groups `by (node)` before and after | Baseline groups by `kubernetes_io_hostname` | The series carry no `node` label until NIC#854 | yes (2026-12-22) |
| 6, 8, 9 | - | Promtail removed in 0.4.0, on Loki chart 6.53.0 | Removed in 0.5.0, on Loki chart 22.6.0 | lgtm-pack#60 takes 0.4.0 for the dependency bumps | yes (2026-12-22) |
| 8 | 25 | Upgrade-stop test starts from the published 0.3.2 | Starts from the published 0.4.0 | The test uses `--reuse-values`, which lgtm-pack#60 rules out when upgrading from 0.3.2 or earlier | yes (2026-12-22) |
| 7 | 17 | NIC `main` commit that contains Slice 3 | Pinned at `bd5d12b2`, the head of NIC#849 | NIC#849 was not merged; re-pinned to its merge commit `084967e9` on 2026-12-23 | yes (2026-12-22) |
| 7 | 17 | The fixture is NIC's rendered text | Em dashes in NIC's comments become hyphens | This repo writes no em dashes; parsed values are identical | yes (2026-12-22) |
| 7 | 18 | Marker query over the whole namespace after a fixed 30 s | Query selects the marker pod, polls, then checks the count again 30 s later | Loki logs the queries it runs, so a retried namespace query counts Loki's own line | yes (2026-12-22) |
| 7 | 18 | New steps after "Verify rollout Job ran successfully" | After the Grafana tests | One Grafana test only works in the first five minutes after Grafana starts | yes (2026-12-22) |
| 7 | 18 | No lint change | `lint.yaml` runs `go vet` and `go test` for the renderer; the rollout step's comment no longer mentions the stub | The new Go test would not run otherwise | yes (2026-12-22) |
| 7 | 19 | Collector resource only | The pack's rollout Job also waits for the collector under Tilt | Without it the Job restarts the first pod while it starts, and `tilt ci` fails | yes (2026-12-22) |
| 7 | 17-19 | One commit per task | Committed at the slice checkpoint | Same ruling as Slices 1 to 4 | yes (2026-12-22) |
