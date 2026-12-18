# Remove Promtail: NIC's collector ships container logs

**Date:** 2026-12-18
**Status:** approved 2026-12-18
**Model routing:** on
**Repos:** nebari-dev/lgtm-pack (primary, this spec), nebari-dev/nebari-infrastructure-core (NIC), a private reference deployment's GitOps repo ("the reference deployment" below)
**Issues:** nebari-dev/lgtm-pack#35 (point 2), nebari-dev/nebari-infrastructure-core#807

## Intent

lgtm-pack ships Promtail as its container log shipper. Grafana has retired Promtail, so it no longer gets security fixes, and its permissions were part of advisory GHSA-w8vc-75gq-m53x (fixed in 0.3.1 by replacing its role). NIC already runs an OpenTelemetry collector DaemonSet on every node, and lgtm-pack already routes that collector's logs, traces and metrics pipelines to Loki, Tempo and Mimir through the `opentelemetry-collector-overrides` ConfigMap. The collector only receives logs over OTLP today. If it read container log files, Promtail would have no job left.

The same NIC collector reads cAdvisor and kubelet metrics through the API server's node proxy, which needs `nodes/proxy`. `nodes/proxy` with `get` also allows running commands in any container: the same class of permission the advisory removed from Promtail. That fix is part of this work.

## Current state (observed 2026-12-18)

- lgtm-pack 0.3.1 on `main` (`99b5d0f`): `chart/Chart.yaml` depends on `promtail` 6.17.1 with no `condition`. `chart/templates/promtail-rbac.yaml` renders ClusterRole and binding `<release>-promtail-discovery` (nodes, services, endpoints, pods; get/list/watch) when `rbac.promtail.create` is true and `promtail.rbac.create` is false. `chart/values.yaml` sets `promtail.config.clients` to Loki's push API.
- `chart/templates/otel-collector-config-patch.yaml` renders `relay.yaml` whose pipelines set only `exporters`, so NIC's receivers and processors survive the collector's list-replacing merge (issue #30). Logs go to Loki's OTLP endpoint (`/otlp`).
- NIC `main`, `pkg/argocd/templates/values/opentelemetry-collector/base.yaml`: collector chart 0.143.0, daemonset mode, `kubernetesAttributes` preset, a ClusterRole adding `nodes` (get/list/watch) and `nodes/proxy` (get). Scrape jobs `kubernetes-cadvisor` and `kubernetes-kubelet` use `role: node` discovery, keep only `${env:K8S_NODE_NAME}`, and set `__address__` to `kubernetes.default.svc:443` with path `/api/v1/nodes/<node>/proxy/metrics[/cadvisor]`. The `debug` exporter has `verbosity: detailed`. The logs pipeline is `receivers: [otlp]`.
- the reference deployment (NIC at `e4d52301`, Kubernetes 1.37, EKS): NIC's collector has no `filelog` receiver and no hostPath mounts. Promtail runs as uid 0 with all capabilities dropped, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, hostPaths `/run/promtail` (positions, writable), `/var/lib/docker/containers`, `/var/log/pods`. On the nodes, `/var/log/pods` is `drwxr-x--- root root` and log files are `-rw-r----- root root`, so a non-root reader cannot read them.
- Collector chart 0.143.0 `logsCollection` preset: appends `filelog` to the existing logs receivers (`templates/_config.tpl:247-255`), includes `/var/log/pods/*/*/*.log`, excludes the collector's own container, `start_at: end`, `container` parser. `storeCheckpoints: true` adds the `file_storage` extension at `/var/lib/otelcol` on a hostPath and sets `runAsUser: 0` only when no `securityContext` is set (`templates/_pod.tpl:31-32`). The `kubeletMetrics` preset sets `K8S_NODE_IP` from `status.hostIP` (`templates/_pod.tpl:60-63`) and grants `nodes/stats`.
- lgtm-pack's bundled dashboards (gnetId 15757-15760, `nebari-gateway-traffic.json`) query Mimir only. No bundled dashboard or rule queries Loki labels. `docs/src/content/docs/local-development.md:80` shows `{namespace="default"}`.

## Goals

- Container logs on NIC clusters come only from NIC's OTel collector; lgtm-pack no longer ships Promtail, its role, or its binding.
- NIC's collector no longer has `nodes/proxy`, and cAdvisor and kubelet metrics keep flowing.
- Clusters move over without a period where every line reaches Loki twice, and clusters on an older NIC keep their logs until they upgrade NIC.

## Non-goals

- NIC#687 (duplicate `kubernetes-pods` scrapes, collector tolerations), although it touches the same NIC file.
- Repointing the other Grafana dependencies to the community chart repo (lgtm-pack#24).
- Mapping OTel label names back to Promtail's (`namespace`, `pod`, `container`).
- Grafana Alloy, or any log shipper bundled in lgtm-pack.

## Anti-goals

- Logs lost silently: a cluster that upgrades lgtm-pack but not NIC must not end up with no container logs unless it chose that.
- Every log line in Loki twice on a cluster during or after the move.
- Turning off TLS verification to make direct kubelet scraping work.
- Giving NIC's collector, on clusters where Promtail ran, a new kind of node access that Promtail did not already have. On NIC clusters without lgtm-pack the collector gains node log access that nothing had before; that is an accepted cost of NIC#807 (logs collected by default, tapas#49 and tapas#351 as consumers), recorded in the NIC PR next to the ADR-0010 deviation (review round 2 F5).

## Constraints

- Reading `/var/log/pods` needs uid 0 on the observed nodes (file modes above).
- lgtm-pack's override sets only pipeline exporters; anything added to a pipeline's receivers or processors must come from NIC's base config.
- lgtm-pack's post-install/post-upgrade hook restarts NIC's collector DaemonSet on every lgtm-pack sync.
- `nodes/proxy` cannot be narrowed by URL path; the only way to drop it is to stop going through the node proxy.
- Direct kubelet scraping is a new network path (pod to node port 10250). NIC's comment says the proxy route was chosen so scraping "works regardless of kubelet network reachability". It has to be checked on every provider NIC supports and with NIC's NetworkPolicy work (NIC#801).
- Downtime during an upgrade is acceptable. A short gap in logs while moving from 0.3.1 to 0.4.0 is fine.

## Approaches

1. **NIC's collector reads the logs (chosen).** NIC turns on the collector chart's `logsCollection` preset; lgtm-pack drops Promtail. Matches NIC#807 and the direction already given on lgtm-pack#35. Costs: installs without NIC bring their own collector; log labels change to OTel names; NIC's collector gets node log read access (Promtail has it today); work spans two repos in order.
2. **lgtm-pack ships its own OTel collector for logs**, on only when NIC's is absent. Keeps logs for installs without NIC, but two collector setups to maintain, and duplicates option 1 on NIC clusters.
3. **Grafana Alloy in lgtm-pack.** Promtail's successor; can keep Promtail's label names and read logs through the API (`pods/log`). Adds another node agent next to NIC's collector and goes against NIC#807.
4. **Keep Promtail, off by default.** Least work, but leaves a component without security fixes in the chart. Dropped.

The user chose option 1 and asked to include the NIC `nodes/proxy` fix in this work.

## Decisions

- **Order.** (1) lgtm-pack 0.3.2 adds a `promtail.enabled` switch, default `true`. (2) NIC turns on log collection and replaces `nodes/proxy`. (3) the reference deployment moves to that NIC and sets `promtail.enabled: false`. (4) lgtm-pack 0.4.0 removes Promtail, after a tagged NIC release that carries step 2, so the docs and the check's message name a real NIC version. The switch keeps older-NIC clusters' logs. While `promtail.enabled` is true, 0.3.2's override also sets `service.pipelines.logs.receivers: [otlp]`, which removes NIC's `filelog` from the logs pipeline, so NIC and lgtm-pack can be upgraded in either order without double ingestion, and turning Promtail off is one lgtm-pack change whose gap is the collector restart (review F3). NIC's release note says to move lgtm-pack to 0.3.2 before the new NIC, since 0.3.1 has no such guard.
- **Checkpoints on.** `storeCheckpoints: true`, so collector restarts (including lgtm-pack's rollout hook) lose no lines. Combined with uid 0 this matches what Promtail does today: root plus one writable host folder.
- **Collector security context set explicitly** to Promtail's: uid 0, all capabilities dropped, no privilege escalation, read-only root filesystem.
- **`debug` exporter at `verbosity: basic`**, so clusters with no backend do not print every collected line again.
- **Direct kubelet scraping** at `${env:K8S_NODE_IP}:10250` for cAdvisor and kubelet metrics, with `nodes/metrics` in place of `nodes/proxy`. TLS verification stays on. The route is chosen per provider in NIC's templated `base.yaml`: direct scraping on providers verified in this work (AWS on the reference deployment, Azure and Hetzner through NIC's `deployment-tests.yml` jobs, whose cloud cost the user accepted); the API server proxy route with `nodes/proxy` on `local` (kind self-signs kubelet certificates; a development cluster), and on `gcp` and `existing` until someone verifies them. A documented overlay switches a cluster between routes (review F2, builder question 1 and 2).
- **Labels.** Use the OTel label names (`k8s_namespace_name`, `k8s_pod_name`, `k8s_container_name`, ...), and set `loki.loki.limits_config.otlp_config.resource_attributes` explicitly in lgtm-pack's values so the chart, not Loki's built-in defaults, owns which attributes become index labels; a render test pins it. The upgrade docs map Promtail's labels to the new ones, including `service_name`, `app` and `job` (review round 2 F4).
- **Preset kept, duplicates accepted for old lgtm-pack.** NIC uses the `logsCollection` preset, not a hand-written pipeline, for long-term maintainability: the preset is maintained upstream and lgtm-pack's override stays exporters-only. Because the preset always adds `filelog` to the `logs` pipeline, a cluster running lgtm-pack 0.3.1 or older with the new NIC (an existing cluster after `--regen-apps`, a new cluster whose pack apps pin an old lgtm-pack, or a rollback from 0.4.0 to 0.3.1) ships every line twice, and on a busy cluster the doubled ingest can hit Loki's rate limit. The user accepted this exposure: it is temporary, it needs lgtm-pack older than 0.3.2, and the affected clusters are known (the reference deployment, the lgtm-pack#35 cluster, another known deployment). The NIC release note and lgtm-pack's upgrade docs say to move lgtm-pack to 0.3.2 or later before the new NIC (review round 2 F1).
- **Connector-fed pipelines stay allowed in the override.** The override rule is "set only `exporters` on NIC's pipelines". lgtm-pack may also define its own pipelines whose receiver is a connector, for example `logs.exporters: [routing/audit]` feeding `logs/shared` and `logs/audit`. NIC's collector image `otel/opentelemetry-collector-k8s:0.143.0` includes the `routing` connector and the `filter` and `transform` processors (checked with `components`). This keeps the door open for tapas#351 (audit events written to stdout must be routed by content away from the shared Loki); this work builds no routing.
- **Installs without NIC** get a documented bring-your-own-collector setup; the chart ships no shipper for them. 0.4.0's `NOTES.txt` says so when `otelCollectorOverrides.enabled` is false (review F7).
- **Local development** (Tilt on k3d) deploys NIC's collector from the same pinned `base.yaml` CI uses (builder question 4, builder's call).
- **Upgrade docs** in 0.4.0 name the required NIC version and cover the label change.
- **OpenTelemetry instrumentation:** nothing new to instrument; this work is the pipeline, and the collector already exposes its own metrics on port 8888.

## Left to the builder

- How the kubelet scrape jobs carry node identity once `__address__` is the node IP (keep `role: node` discovery or use a static target), as long as existing series and labels the dashboards use survive.
- Whether `nodes/stats` is also needed (only if the `kubeletstats` receiver is used).
- How lgtm-pack's tests enforce the absence of Promtail and `nodes/proxy`.

## Program Design
**Scale:** full

Paths are relative to each repo's root. `Verified by` commands run from the lgtm-pack root with NIC and the reference deployment checked out beside it (`../nebari-infrastructure-core`, `<gitops-repo>`) and `origin/main` fetched in both. Line numbers for NIC are from `origin/main` at `86c517f3`.

### Existing patterns
| Pattern | Tag | Source | Promote? |
|---|---|---|---|
| A software pack customizes NIC's collector only through ConfigMap `opentelemetry-collector-overrides` (key `relay.yaml`) in `monitoring`; one pack owns it | [documented: NIC `docs/adr/0008-otel-collector-software-pack-override-point.md`] | NIC `pkg/argocd/templates/values/opentelemetry-collector/base.yaml`, lgtm-pack `chart/templates/otel-collector-config-patch.yaml` | n/a |
| Lists are replaced, not appended, when collector configs merge: a list in the override replaces NIC's whole list | [documented: NIC ADR-0008 "Merge Behavior"] | lgtm-pack `chart/templates/otel-collector-config-patch.yaml` | n/a |
| On NIC's three pipelines (`logs`, `traces`, `metrics`) lgtm-pack's override sets only `exporters`, so NIC's receivers and processors survive (issue #30); a render test enforces it for those three. Pipelines the override defines itself are not covered by the rule | [inferred] | lgtm-pack `chart/tests/assert-rendering.sh:84-95` | yes |
| Operators change a foundational app's Helm values with files in `values/<app>/overlays/*.yaml`; NIC never writes overlays, so they survive `--regen-apps`; maps merge and lists replace | [documented: NIC `docs/adr/0014-helm-valuefiles-overlay-seam.md`, `docs/helm-value-overlays.md`] | NIC `pkg/argocd/templates/apps/opentelemetry-collector.yaml` | n/a |
| Foundational software is verified on a real cluster by the pytest user-journey suite in `tests/user_journeys/`, run against a kubeconfig by hand or by the dispatched and release-time `deployment-tests.yml` jobs, not on pull requests | [documented: NIC `docs/adr/0017-user-journey-tests-for-foundational-software.md`] | NIC `tests/user_journeys/journeys/test_smoke.py`, `.github/workflows/deployment-tests.yml:3-19` | n/a |
| Standard mode allows the debug exporter and broad collector RBAC; hardened mode drops `nodes/proxy`, forbids the debug exporter, and requires an admission policy that blocks hostPath | [documented: NIC `docs/adr/0010-high-security-mode.md`] | NIC ADR-0010 lines 65 and 69 | n/a |
| NIC's `values/<app>/base.yaml` files are Go templates rendered with `TemplateData`; what differs by provider reaches them as a field each cluster provider sets in `cluster.InfraSettings` (for example `StorageClass`, `LonghornEnabled`), not as a switch on the provider's name | [inferred] | NIC `pkg/argocd/writer.go` (`TemplateData`, `NewTemplateData`, `processTemplate`), `pkg/argocd/templates/values/keycloak/base.yaml` | yes |
| NIC's value files are checked by Go tests that read the embedded `base.yaml` and assert on its content | [inferred] | NIC `pkg/argocd/writer_test.go` (`TestWriteApplication_OtelCollector_OverridesExtensionPoint`, the resources table at the `opentelemetry collector` case) | no |
| The reference deployment's `apps/` files that NIC generates are not edited by hand; changes go in overlays, and hand edits are listed in the RUNBOOK with their repair step | [documented: the reference deployment `docs/RUNBOOK.md`] | The reference deployment `apps/values/nebari-landingpage/overlays/` | n/a |
| The reference deployment records each cross-component interface as a row in `docs/architecture/contracts.md` | [documented: the reference deployment `docs/architecture/contracts.md`] | same file | n/a |
| An optional subchart is switched by a `condition:` on its `Chart.yaml` dependency | [inferred] | lgtm-pack `chart/Chart.yaml` (`mimir-distributed.enabled`) | no |
| A subchart role that grants too much is turned off and replaced by a narrower template in this chart, switched by `rbac.<component>.create` | [inferred] | lgtm-pack `chart/templates/promtail-rbac.yaml`, `chart/templates/grafana-rbac.yaml`, `chart/values.yaml:96-108` | yes |
| A default that an upgrade with `--reuse-values` would drop is guarded in the template, so the safe behavior holds when the key is missing. A subchart `condition:` already treats a missing key as enabled | [inferred] | lgtm-pack `chart/templates/_helpers.tpl:177-184` (`require-rbac-values`), `chart/tests/assert-rendering.sh:244-248` | yes |
| No role the chart renders may grant Secrets, `nodes/proxy`, exec, token minting or a wildcard subresource; a render test enforces it | [inferred] | lgtm-pack `chart/tests/assert-rendering.sh:171-196` | yes |
| Render behavior is tested by one bash script over `helm template` and `yq`; cluster behavior is tested by `.github/workflows/test.yaml` on k3d against a stub DaemonSet named like NIC's | [inferred] | lgtm-pack `chart/tests/assert-rendering.sh`, `.github/workflows/test.yaml:36-63` | no |
| The chart acts on NIC's collector DaemonSet only from Helm hook Jobs, each with its own ServiceAccount and a Role that names that one DaemonSet | [inferred] | lgtm-pack `chart/templates/otel-collector-config-patch.yaml` (Role rules, Job script) | yes |

### Component contracts
| Contract | Status | Owner | Consumers | Verified by | Promote? | Notes |
|---|---|---|---|---|---|---|
| Chart value `promtail.enabled` | new | lgtm-pack 0.3.2 | The reference deployment `apps/pack-values/lgtm-pack.yaml` (sets it `false` in step 3 and keeps it through 0.4.0) | n/a (new) | n/a | Default `true`; unset or null counts as `true` everywhere it is read. Switches Promtail and, with it, the logs receiver pin in the override. Ignored by 0.4.0 |
| Chart values `promtail.*` and `rbac.promtail.create`, and the Promtail objects they produce | changed-breaking | lgtm-pack | lgtm-pack's own docs, tests and `values.yaml`; the reference deployment sets none of these keys but its RUNBOOK expects Promtail pods | `grep -rn -i promtail chart/Chart.yaml chart/values.yaml chart/templates chart/tests docs/src dev examples Tiltfile README.md .github` and `git -C <gitops-repo> grep -n -i promtail origin/main -- apps config.yaml docs/RUNBOOK.md docs/architecture` | no | Removed in 0.4.0; leftover keys are ignored |
| Loki label names on container logs | changed-breaking (implicit) | lgtm-pack (`loki.loki.limits_config.otlp_config.resource_attributes`, set explicitly from 0.4.0) with NIC (resource attributes) | lgtm-pack `docs/src/content/docs/local-development.md:80`; the reference deployment `docs/RUNBOOK.md`; saved queries and alerts of any user, which cannot be listed | `grep -rn -F -e '{namespace=' -e '{pod=' -e '{container=' -e '{job=' -e '{app=' chart/dashboards chart/templates chart/values.yaml docs/src README.md examples dev` and `git -C <gitops-repo> grep -n -F -e '{namespace=' -e '{pod=' -e '{container=' -e '{job=' -e '{app=' origin/main -- apps docs/RUNBOOK.md` | yes | `namespace`, `pod`, `container` become `k8s_namespace_name`, `k8s_pod_name`, `k8s_container_name`; the docs also map `service_name`, `app`, `job` |
| Chart value `loki.loki.limits_config.otlp_config.resource_attributes`: which OTLP resource attributes become Loki index labels | new | lgtm-pack 0.4.0 | every OTLP log stream in the pack's Loki, including applications that already push OTLP; the reference deployment sets other keys under `loki.loki.limits_config` | `grep -n -e otlp_config -e limits_config chart/values.yaml chart/templates/*.yaml` and `git -C <gitops-repo> grep -n -e limits_config -e otlp_config origin/main -- apps/pack-values` | n/a | Not set by the chart today, so Loki's built-in list applies. 0.4.0 sets Loki 3.6.5's built-in list verbatim with `ignore_defaults: true`, so no existing stream changes |
| Override ConfigMap `opentelemetry-collector-overrides`, key `relay.yaml`, namespace `monitoring` | unchanged | NIC (ADR-0008) | lgtm-pack override template; the reference deployment through lgtm-pack | `git -C ../nebari-infrastructure-core grep -n opentelemetry-collector-overrides origin/main -- pkg` and `grep -rn opentelemetry-collector-overrides chart/templates chart/values.yaml .github` | n/a | Name, key and namespace stay. The override may also define pipelines of its own that are fed by a connector (tapas#351) |
| Content of `relay.yaml`: which pipeline keys the override sets | changed-compatible (implicit) | lgtm-pack | NIC's collector (merges it); lgtm-pack `assert-rendering.sh:84-95` and `.github/workflows/test.yaml` (assert on it); `docs/src/content/docs/otel-collector.md` (shows it) | `grep -rn -e 'pipelines' -e 'relay.yaml' chart/templates chart/tests .github docs/src/content/docs/otel-collector.md` | yes | 0.3.2 with `promtail.enabled: true` adds `logs.receivers: [otlp]`. Exporters-only again when it is `false`, and always in 0.4.0 |
| NIC's base logs pipeline includes container logs | new | NIC (ADR-0008 contract surface) | lgtm-pack 0.3.1 and older (route everything in `logs` to Loki, so every line arrives twice next to Promtail: accepted); lgtm-pack 0.3.2 (removes them from the pipeline while Promtail is on); lgtm-pack 0.4.0 (has no shipper of its own; its pre-upgrade hook checks for it) | n/a (new) | n/a | Comes from the collector chart's `logsCollection` preset, not a hand-written pipeline. Receiver name `filelog`, added to `logs.receivers` after `otlp`. Observable as a hostPath volume with path `/var/log/pods` on the collector DaemonSet |
| Collector DaemonSet name `opentelemetry-collector-agent` in `monitoring` | unchanged (implicit) | NIC (collector chart naming with release `opentelemetry-collector`) | lgtm-pack `otelCollectorOverrides.daemonSetName`, both hook Roles and Jobs, CI; the reference deployment contracts row | `grep -rn opentelemetry-collector-agent chart/templates chart/values.yaml .github` and `git -C <gitops-repo> grep -n opentelemetry-collector-agent origin/main -- docs/architecture` | yes | The new check reads the same object the rollout hook restarts |
| Chart value `otelCollectorOverrides.requireContainerLogs` | new | lgtm-pack 0.4.0 | installs whose collector is not NIC's | n/a (new) | n/a | Default `true`. Only an explicit `false` skips the check; unset or null counts as `true` |
| Collector ClusterRole rules and kubelet scrape route, per provider | changed-breaking | NIC `base.yaml` (`clusterRole.rules`, the two scrape jobs) | the `kubernetes-cadvisor` and `kubernetes-kubelet` scrape jobs in the same file; NIC tests that read `base.yaml` raw; lgtm-pack CI and Tilt from 0.4.0 | `git -C ../nebari-infrastructure-core grep -n -e nodes/proxy -e /proxy/metrics origin/main -- pkg tests` and `git -C ../nebari-infrastructure-core grep -n -e 'opentelemetry-collector/base.yaml' origin/main -- pkg tests` | yes | Direct route with `nodes/metrics` on `aws`, `azure`, `hetzner`; proxy route with `nodes/proxy` on `local`, `gcp`, `existing` |
| Provider capability `cluster.InfraSettings.KubeletDirectScrape`, copied to `TemplateData` | new | NIC cluster providers | NIC `base.yaml` template for the collector | n/a (new) | n/a | `bool`. The zero value means the proxy route, so `local`, `gcp` and `existing` need no code |
| Series from jobs `kubernetes-cadvisor` and `kubernetes-kubelet` | changed-compatible (implicit) | NIC `base.yaml` scrape jobs | lgtm-pack Kubernetes Views dashboards (gnetId 15757-15760, fetched at deploy time) and `docs/src/content/docs/otel-collector.md:65` | `git -C ../nebari-infrastructure-core grep -n -e kubernetes-cadvisor -e kubernetes-kubelet origin/main -- pkg tests` and `grep -rn -e kubernetes-cadvisor -e kubernetes-kubelet -e gnetId chart/templates chart/values.yaml chart/dashboards docs/src` | yes | Job names, metric names and node labels stay on both routes. On the direct route `instance` changes from `kubernetes.default.svc:443` to `<node IP>:10250` |
| Values overlay seam `values/opentelemetry-collector/overlays/*.yaml` | unchanged | NIC (ADR-0014) | three new documented overlays (preset off; switch to proxy; switch to direct); the reference deployment's temporary trial overlay | `git -C ../nebari-infrastructure-core ls-tree -r --name-only origin/main pkg/argocd/templates/values/opentelemetry-collector` and `git -C <gitops-repo> ls-tree -r --name-only origin/main apps/values/opentelemetry-collector` | n/a | Neither repo has a collector overlay today |
| Loki OTLP push endpoint `http://<release>-loki.<namespace>:3100/otlp` | unchanged | lgtm-pack | NIC's collector through the override; applications that push OTLP directly; bring-your-own collectors through the new docs | `grep -rn -e '3100/otlp' chart/templates docs/src` | yes | Becomes the only way container logs reach Loki |
| The reference deployment "OTLP endpoint" row | changed-compatible | The reference deployment `docs/architecture/contracts.md` | Tapas `telemetry.otlpEndpoint`; lgtm-pack | `git -C <gitops-repo> grep -n -e 'OTLP endpoint' origin/main -- docs/architecture/contracts.md` | n/a | Gains: the collector also ships container logs, and lgtm-pack 0.4.0 depends on that |
| NIC's collector values rendered for one provider, and the collector chart version NIC pins, both from one pinned NIC commit | new (implicit) | NIC | lgtm-pack CI (`.github/workflows/test.yaml`) and Tilt, from 0.4.0 | n/a (new) | n/a | A committed fixture in lgtm-pack, rendered for `local` (proxy route, works on k3d), regenerated by a script from the pinned NIC ref. NIC has no render command today; how the script renders is the builder's choice |
| Helm install notes (`NOTES.txt`) | new | lgtm-pack 0.4.0 | people running `helm install` or `helm upgrade`; Argo CD does not show notes | n/a (new) | n/a | Printed only when `otelCollectorOverrides.enabled` is `false` |

**`promtail.enabled`.** With `true` (the default) 0.3.2 renders what 0.3.1 renders, plus one line in `relay.yaml` (see "Content of `relay.yaml`"). With `false` the Promtail subchart, the `<release>-promtail-discovery` ClusterRole and its binding are not rendered, and the override is exporters-only. Helm's `condition:` treats a missing key as enabled, so the templates that read the switch (`promtail-rbac.yaml`, the receivers pin) test `ne .Values.promtail.enabled false` to agree with it: after `helm upgrade --reuse-values` from 0.3.1, where the key does not exist, Promtail, its role, its binding and the pin are all still there. The chart does not check whether anything else ships logs: turning it off is the caller's choice. 0.4.0 ignores the key, so the reference deployment can keep `false` in its values through 0.4.0; a rollback to 0.3.2 then does not bring Promtail back.

**`promtail.*` and `rbac.promtail.create`.** In 0.4.0 the dependency, the template and the values are gone. A values file that still sets them renders without error and without effect. The upgrade docs list the removed keys. `rbac.defaultsLoaded` and its guard stay.

**Loki label names.** Promtail attached `namespace`, `pod`, `container` (and `app`, `job`, `node_name`). After the move, labels are whatever Loki derives from the OTLP resource attributes the collector sets: `k8s_namespace_name`, `k8s_pod_name`, `k8s_container_name` and others. Nothing maps the old names back (non-goal). Queries, alerts and dashboards that use the old names return nothing, with no error. The 0.4.0 upgrade docs carry the mapping, including `service_name`, `app` and `job`; lgtm-pack's and the reference deployment's own examples are updated.

**`otlp_config.resource_attributes`.** From 0.4.0 lgtm-pack's values name the resource attributes Loki turns into index labels, so the label names in the docs are the chart's promise and a Loki upgrade cannot change them. A render test pins the list. It applies to every OTLP stream, not only container logs, so the list is Loki 3.6.5's built-in one verbatim (`DefaultOTLPResourceAttributesAsIndexLabels`, `pkg/loghttp/push/otlp_config.go:55-74` at `v3.6.5`): no stream that exists today gets different labels, and `ignore_defaults: true` means a later Loki bump cannot change them. It ships in 0.4.0, so clusters that turn Promtail off on 0.3.2 run on Loki's built-in list until then, which is the same list. A values file that sets other keys under `loki.loki.limits_config` (the reference deployment sets `retention_period`) keeps this one, because Helm merges maps.

**Override ConfigMap.** Unchanged. lgtm-pack never adds `filelog` itself: the hostPath mounts can only come from NIC's chart values. The rule for the override is "on NIC's pipelines, set only `exporters`". It does not forbid the override from defining pipelines of its own whose receiver is a connector, because such a pipeline has a receiver and does not restate any NIC list. Example: `logs.exporters: [routing/audit]`, with the `routing/audit` connector feeding `logs/shared` (to Loki) and `logs/audit` (elsewhere). NIC's collector image `otel/opentelemetry-collector-k8s:0.143.0` includes the `routing` connector and the `filter` and `transform` processors. This is what tapas#351 needs to route audit events written to stdout away from the shared Loki. No routing is built in this work.

**Content of `relay.yaml`.** In 0.3.2, while `promtail.enabled` is true, the logs pipeline also sets `receivers: [otlp]`. Because lists are replaced on merge, this drops NIC's `filelog` from the logs pipeline on a NIC that has it, and changes nothing on a NIC that does not. Promtail and the collector therefore never both ship container logs, whichever of NIC and lgtm-pack is upgraded first. The `filelog` receiver stays defined but unused, which the collector allows. Processors are never set, so the `k8sattributes` processor survives (issue #30). Traces and metrics pipelines stay exporters-only. This relies on NIC's logs pipeline having no receiver other than `otlp` and `filelog`; a third one would also be dropped while Promtail is on. The pin is rendered unless `promtail.enabled` is explicitly `false`.

**Base logs pipeline includes container logs.** NIC promises that, by default, the collector's `logs` pipeline receives every container's stdout and stderr from each node through a receiver named `filelog`, with `k8s.namespace.name`, `k8s.pod.name` and `k8s.container.name` set. An operator can turn it off with the documented overlay; a pack that depends on it then gets no container logs, and lgtm-pack's check says so. NIC adds this to ADR-0008's contract surface and a Go test asserts it on the rendered `base.yaml`. lgtm-pack 0.4.0 is released only after a tagged NIC release carries it. NIC uses the chart's preset and writes no pipeline by hand, so the preset always puts `filelog` in `logs`. A cluster on lgtm-pack 0.3.1 or older with this NIC (after `--regen-apps`, a new cluster that pins an old lgtm-pack, or a rollback from 0.4.0 to 0.3.1) therefore gets every line twice, and the doubled ingest can reach Loki's rate limit. The user accepted this: it is temporary and the affected clusters are known (the reference deployment, the lgtm-pack#35 cluster, another known deployment). The NIC release note and lgtm-pack's upgrade docs say to move to 0.3.2 or later first.

**DaemonSet name.** Unchanged. The check reads the object the rollout hook already gets and patches.

**`otelCollectorOverrides.requireContainerLogs`.** Unless it is explicitly `false`, a pre-install and pre-upgrade hook Job fails when the collector DaemonSet has no hostPath volume for `/var/log/pods`. A failed pre-upgrade hook stops the upgrade (in Argo CD, a failed PreSync stops the sync) before Promtail is removed. If the DaemonSet does not exist yet, the Job waits up to 5 minutes for it, as the rollout hook does, and then fails. Either failure message names what is missing, the NIC release that adds it, and `otelCollectorOverrides.requireContainerLogs: false` as the opt-out. If the `monitoring` namespace itself is missing, Helm cannot create the hook's ServiceAccount and fails at once with its own error, as it already does for the override ConfigMap. The template tests `ne <value> false`, so `helm upgrade --reuse-values` from 0.3.x, where the key does not exist, still runs the check. With `otelCollectorOverrides.enabled: false` there are no hooks and no check; `NOTES.txt` covers that case.

**ClusterRole and scrape route.** NIC renders one of two routes. Direct: the jobs scrape `https://${env:K8S_NODE_IP}:10250` with the service account's CA and token, and the role has `nodes/metrics` and no `nodes/proxy`. Proxy: the jobs and the role stay as they are today. Direct is rendered for `aws`, `azure` and `hetzner`, each after it is verified in this work; proxy for `local`, `gcp` and `existing`. Neither route sets `insecure_skip_verify`. The service account cannot read Secrets on either route. Whether `nodes` get/list/watch stays on the direct route depends on the builder's choice of discovery. `base.yaml` becomes provider-dependent, so every reader of the raw file must render it first.

**Provider capability.** Each cluster provider states in `InfraSettings.KubeletDirectScrape` whether its kubelets can be scraped directly; the collector template reads that and nothing else about the provider. `aws`, `azure` and `hetzner` set it to true once verified. A provider that says nothing gets the proxy route.

**cAdvisor and kubelet series.** Job names, metric names and the node labels copied by `labelmap` stay as they are on both routes. Each collector pod still scrapes only its own node. On the direct route the `instance` label's value changes because the target address does.

**Overlay seam.** Unchanged. NIC documents three overlays in `docs/helm-value-overlays.md`: one sets `presets.logsCollection.enabled: false`; one replaces `clusterRole.rules` and the scrape jobs with the proxy versions; one replaces them with the direct versions. Lists are replaced whole, which the seam already documents.

**Loki OTLP endpoint.** Unchanged. The bring-your-own-collector docs give a collector config that reads `/var/log/pods` and exports to this endpoint.

**The reference deployment contracts row.** The row keeps its endpoint and names; its Shape cell gains the container-logs promise and the NIC version it starts with.

**NIC's rendered collector values.** lgtm-pack commits a fixture: NIC's collector values rendered for the `local` provider, and the collector chart version NIC pins, both from one pinned NIC commit. A small script regenerates it; CI and Tilt only read the file, so neither needs NIC's toolchain. Bumping the pin is a deliberate lgtm-pack change that shows up as a diff of the fixture. Because `local` uses the proxy route, lgtm-pack's cluster test covers the logs path and the check, not direct kubelet scraping; that is NIC's to test.

**`NOTES.txt`.** When `otelCollectorOverrides.enabled` is false, the notes say the chart ships no container log collector and link to the bring-your-own-collector docs. Otherwise they say nothing about logs.

### Deviations
| Pattern | Deviation | Reason |
|---|---|---|
| NIC ADR-0010: hardened mode's admission policy blocks hostPath and privileged pods | The base collector mounts hostPaths `/var/log/pods`, `/var/lib/docker/containers` (read-only) and `/var/lib/otelcol` (writable), and runs as uid 0 | Container log files are root-only on the nodes; Promtail has the same access today. On NIC clusters without lgtm-pack nothing had this access before; that is an accepted cost of NIC#807. The NIC PR records both, and that the collector needs an exemption when the admission policy (#480) lands |
| NIC ADR-0010: hardened mode has no debug exporter and no `nodes/proxy` | The debug exporter stays in the base config, at `verbosity: basic`; `nodes/proxy` stays on `local`, `gcp` and `existing` | Hardened mode is not built yet; standard mode allows both. This change stops the exporter from printing every log line and removes `nodes/proxy` where direct scraping is verified |
| lgtm-pack: override pipelines set only `exporters` (issue #30 rule, `assert-rendering.sh:84-95`) | In 0.3.2, while `promtail.enabled` is true, the logs pipeline also sets `receivers: [otlp]` | It is what keeps Promtail and NIC's `filelog` from both shipping every line. Processors are still never set, which is what issue #30 was about. The user approved the requirement change (Q42): in 0.3.2 the assertion requires exporters only, except `logs.receivers: [otlp]` exactly when `promtail.enabled` is true; in 0.4.0 it is exporters only on all pipelines again |

### Data models and types

No database schema change. The data shapes are Helm values, collector config, and one new NIC template field.

NIC provider capability (follows `StorageClass` and `LonghornEnabled`):

```go
// pkg/providers/cluster: InfraSettings
// pkg/argocd: TemplateData, copied in NewTemplateData
KubeletDirectScrape bool // true on aws, azure, hetzner; zero value (proxy route) elsewhere
```

NIC `pkg/argocd/templates/values/opentelemetry-collector/base.yaml`, changed and added keys only:

```yaml
presets:
  kubernetesAttributes:
    enabled: true            # unchanged; also the source of K8S_NODE_NAME and K8S_NODE_IP
  logsCollection:
    enabled: true            # adds filelog to the logs pipeline's receivers
    storeCheckpoints: true   # file_storage extension at hostPath /var/lib/otelcol
securityContext:             # set in full: the chart only adds uid 0 itself when this is empty
  runAsUser: 0
  runAsGroup: 0
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities:
    drop: [ALL]
tolerations:
  - key: node-role.kubernetes.io/master
    operator: Exists
    effect: NoSchedule
  - key: node-role.kubernetes.io/control-plane
    operator: Exists
    effect: NoSchedule
clusterRole:
  create: true
  rules:
    # direct route: nodes/metrics get (nodes get/list/watch only if role: node discovery is kept, builder)
    # proxy route:  nodes get/list/watch and nodes/proxy get, as today
config:
  receivers:
    prometheus:
      config:
        scrape_configs:
          # kubernetes-pods: unchanged
          # kubernetes-cadvisor, kubernetes-kubelet:
          #   direct route: target ${env:K8S_NODE_IP}:10250, paths /metrics/cadvisor and /metrics,
          #                 scheme https, the service account's CA file and token
          #   proxy route:  as today
  exporters:
    debug:
      verbosity: basic
```

Invariants, on the rendered file: with the direct route no rule names `nodes/proxy` and `nodes/metrics` is present; with the proxy route the rules and jobs equal today's; on both routes there is no `insecure_skip_verify: true`, the `logs` pipeline's receivers in `config` stay `[otlp]` (the preset appends `filelog` at render time), and the job names `kubernetes-cadvisor` and `kubernetes-kubelet` are kept.

lgtm-pack `chart/Chart.yaml`, `chart/values.yaml` and the rendered `relay.yaml`:

```yaml
# 0.3.2 Chart.yaml (Chart.lock regenerated and committed with it)
dependencies:
  - name: promtail
    version: 6.17.1
    repository: https://grafana.github.io/helm-charts
    condition: promtail.enabled
# 0.3.2 values.yaml
promtail:
  enabled: true
# 0.3.2 relay.yaml, logs pipeline
service:
  pipelines:
    logs:
      receivers: [otlp]        # rendered only while promtail.enabled is true
      exporters: [otlphttp/loki]

# 0.4.0: the promtail dependency, the promtail: block and rbac.promtail are deleted;
# relay.yaml sets only exporters on logs, traces and metrics.
otelCollectorOverrides:
  requireContainerLogs: true   # only an explicit false skips the pre-upgrade check
loki:
  loki:
    limits_config:
      otlp_config:
        resource_attributes:
          ignore_defaults: true
          attributes_config:
            - action: index_label
              attributes:          # Loki 3.6.5's built-in list, verbatim and in its order
                - service.name
                - service.namespace
                - service.instance.id
                - deployment.environment
                - deployment.environment.name
                - cloud.region
                - cloud.availability_zone
                - k8s.cluster.name
                - k8s.namespace.name
                - k8s.pod.name
                - k8s.container.name
                - container.name
                - k8s.replicaset.name
                - k8s.deployment.name
                - k8s.statefulset.name
                - k8s.daemonset.name
                - k8s.cronjob.name
                - k8s.job.name
```

Not built here, shown so the override rule is read correctly (tapas#351):

```yaml
# relay.yaml: a pack-defined, connector-fed pipeline next to NIC's logs pipeline
connectors:
  routing/audit: {}            # routes by content
service:
  pipelines:
    logs:
      exporters: [routing/audit]   # still only exporters on NIC's pipeline
    logs/shared:
      receivers: [routing/audit]
      exporters: [otlphttp/loki]
    logs/audit:
      receivers: [routing/audit]
      exporters: []                # wherever audit events go
```

Node state: the checkpoint directory `/var/lib/otelcol` on every node. It survives reboots and is not removed when the collector is uninstalled. Promtail's `/run/promtail` is left behind on nodes until their next reboot.

### Method signatures

lgtm-pack chart values:

```text
0.3.2  promtail.enabled: bool = true (unset or null counts as true: templates test `ne .Values.promtail.enabled false`)
0.4.0  removed: promtail.*, rbac.promtail.create (leftover keys ignored)
0.4.0  otelCollectorOverrides.requireContainerLogs: bool = true (unset or null counts as true)
0.4.0  loki.loki.limits_config.otlp_config.resource_attributes: ignore_defaults true, one index_label entry with
       Loki 3.6.5's 18 built-in attributes
kept   rbac.defaultsLoaded, rbac.grafana.create, otelCollectorOverrides.{enabled,namespace,daemonSetName,rolloutImage,imagePullPolicy}
```

lgtm-pack hook Jobs (`chart/templates/otel-collector-config-patch.yaml`), 0.4.0:

```text
check Job    new; helm.sh/hook: pre-install,pre-upgrade (Argo CD: PreSync)
  rendered   when otelCollectorOverrides.enabled and requireContainerLogs is not false
  objects    its own ServiceAccount, Role, RoleBinding at lower hook weights than the Job
  RBAC       get on the one DaemonSet named by daemonSetName; nothing else
  inputs     NS, DS
  steps      1. wait up to 5m for DS in NS; if it never appears, fail with the message below
             2. read DS .spec.template.spec.volumes[*].hostPath.path;
                if none equals /var/log/pods, fail with the message below
  message    what is missing, the NIC release that adds it, and
             otelCollectorOverrides.requireContainerLogs: false as the opt-out
  exit       non-zero fails the hook, which stops the install, upgrade or sync before any
             chart resource is changed

rollout Job  existing; helm.sh/hook: post-install,post-upgrade; unchanged
  steps      wait up to 5m for DS, rollout restart, rollout status
  RBAC       unchanged: get and patch on that DaemonSet, list and watch on daemonsets in NS
```

NIC Go (`pkg/argocd`), tests table-driven over the rendered template with the capability on and off:

```go
// rendered with KubeletDirectScrape true and false
func TestOtelCollectorBase_ContainerLogs(t *testing.T) // both routes: preset on, checkpoints on, security context, tolerations
func TestOtelCollectorBase_KubeletRoute(t *testing.T)  // direct: nodes/metrics, no nodes/proxy, node IP target;
                                                       // proxy: today's rules and jobs; neither: insecure_skip_verify
```

NIC user journey (`tests/user_journeys/journeys/`), route-aware:

```python
def test_collector_cannot_read_secrets(cluster): ...
def test_collector_node_proxy_access_matches_route(cluster): ...   # denied on a direct-route cluster
def test_collector_scrapes_kubelet_metrics(cluster): ...
```

### Program layout

```text
lgtm-pack (0.3.2)
~ chart/Chart.yaml                       version 0.3.2; condition on promtail (pattern: mimir-distributed condition)
~ chart/Chart.lock                       regenerated with helm dependency update and committed
~ chart/values.yaml                      promtail.enabled: true
~ chart/templates/promtail-rbac.yaml     off only when promtail.enabled is explicitly false (pattern: rbac.<component>.create switch)
~ chart/templates/otel-collector-config-patch.yaml   logs receivers pinned to [otlp] unless promtail.enabled is explicitly false
~ chart/tests/assert-rendering.sh        switch-off cases; promtail.enabled=null case keeps role, binding and pin;
                                         exporters-only rule allows logs.receivers [otlp] only while Promtail is on;
                                         default render equals 0.3.1 except that line, password pinned
~ docs/src/content/docs/configuration.md the switch
~ docs/src/content/docs/otel-collector.md  the rendered override with the receivers line

lgtm-pack (0.4.0, after a tagged NIC release)
~ chart/Chart.yaml, chart/Chart.lock     version 0.4.0; promtail dependency removed
~ chart/values.yaml                      promtail block and rbac.promtail removed; otelCollectorOverrides.requireContainerLogs added;
                                         loki.loki.limits_config.otlp_config.resource_attributes set
- chart/templates/promtail-rbac.yaml     deleted
~ chart/templates/otel-collector-config-patch.yaml   pre-install,pre-upgrade check Job with its ServiceAccount, Role, RoleBinding;
                                         override exporters-only again (pattern: existing hook Job)
+ chart/templates/NOTES.txt              no log collector when the override is disabled
~ chart/tests/assert-rendering.sh        no object named *promtail*; Promtail cases removed; nodes/proxy rule kept;
                                         check Job rendered by default, with requireContainerLogs null, not with false;
                                         the Loki resource-attribute list is pinned
~ .github/workflows/test.yaml            real collector from the committed fixture; marker line reaches Loki;
                                         upgrade is stopped against a DaemonSet without the mount
~ Tiltfile, dev/                         local development deploys NIC's collector from the same fixture as CI
~ docs/src/content/docs/deployment.md    "Upgrading from 0.3.x": required NIC release, 0.3.2 or later before the new NIC,
                                         label mapping (with service_name, app, job), removed keys
~ docs/src/content/docs/otel-collector.md  container logs path, the check, bring-your-own collector, checkpoint folder,
                                         the override rule and connector-fed pipelines (tapas#351)
~ docs/src/content/docs/{index,architecture,configuration,getting-started,local-development}.md   Promtail removed, new label names
+ dev/<fixture>                          NIC's collector values rendered for local, plus the pinned NIC ref and chart version
+ scripts/<regenerate fixture>           rewrites the fixture from the pinned NIC ref (file names and render method: builder)

NIC
~ pkg/providers/cluster (InfraSettings) and aws, azure, hetzner providers   KubeletDirectScrape (pattern: StorageClass, LonghornEnabled)
~ pkg/argocd/writer.go                   TemplateData field, set in NewTemplateData
~ pkg/argocd/templates/values/opentelemetry-collector/base.yaml   logs preset; route chosen by the capability
~ pkg/argocd/writer_test.go or + pkg/argocd/otel_collector_test.go   render, then assert; existing raw-file assertions on this
                                         file move to the rendered output (shares the #687 helper if that lands first)
+ tests/user_journeys/journeys/test_telemetry.py   (pattern: ADR-0017)
~ docs/adr/0008-otel-collector-software-pack-override-point.md    contract surface gains container logs
~ docs/helm-value-overlays.md            the three collector overlays; which providers keep nodes/proxy
  release notes and PR text              move lgtm-pack to 0.3.2 or later before this NIC (older ones double every line);
                                         routes per provider; overlays; node log access on clusters without lgtm-pack

The reference deployment
~ apps/pack-apps/lgtm-pack.yaml          targetRevision 0.3.2, later 0.4.0
~ apps/pack-values/lgtm-pack.yaml        promtail.enabled: false, kept through 0.4.0, removed in a later cleanup
+ apps/values/opentelemetry-collector/overlays/<trial>.yaml   temporary, for the pre-cutover check only, deleted before the NIC upgrade
~ apps/values/opentelemetry-collector/base.yaml   written by nic deploy --regen-apps, not by hand
~ apps/manifests/networking/envoyproxy.yaml       access-log block restored after regen (runbook)
~ docs/architecture/contracts.md         "OTLP endpoint" row
~ docs/RUNBOOK.md                        NIC pin, Promtail mention, Loki query;
                                         cutover abort criteria and rollback
```

### Call stacks

```text
Production: container logs (NIC with the change, Promtail off or lgtm-pack 0.4.0)
  container stdout/stderr
    → kubelet writes /var/log/pods/<ns>_<pod>_<uid>/<container>/<n>.log
      → collector DaemonSet pod on that node (uid 0, hostPath read-only)
        → filelog receiver (container parser; offsets in file_storage at /var/lib/otelcol)
          → logs pipeline: k8sattributes, memory_limiter, batch (NIC base)
            → exporters [otlphttp/loki] (from lgtm-pack's relay.yaml)
              → Loki /otlp → labels k8s_namespace_name, k8s_pod_name, k8s_container_name

Production: container logs, lgtm-pack 0.3.2 with promtail.enabled true (any NIC)
  Promtail DaemonSet → Loki push API                       the only shipper
  collector logs pipeline receivers = [otlp] (relay.yaml replaces NIC's list); filelog defined, unused

Production: container logs, NIC without lgtm-pack
  ... same up to the logs pipeline
            → exporters [debug] at verbosity basic (counts only, no log bodies)

Production: cAdvisor and kubelet metrics, direct route (aws, azure, hetzner)
  prometheus receiver, jobs kubernetes-cadvisor and kubernetes-kubelet
    → https://${K8S_NODE_IP}:10250/metrics[/cadvisor], service account token, CA verified
      → kubelet asks the API server: may this account get nodes/metrics
    → metrics pipeline → exporters [otlphttp/mimir] → Mimir

Production: cAdvisor and kubelet metrics, proxy route (local, gcp, existing)
  as today: https://kubernetes.default.svc:443/api/v1/nodes/<node>/proxy/metrics[/cadvisor], nodes/proxy

Production: nic deploy
  nic deploy → cluster provider → InfraSettings (capability) → NewTemplateData → processTemplate(base.yaml)
    → values/opentelemetry-collector/base.yaml in the GitOps repo → Argo CD → collector DaemonSet

Production: lgtm-pack 0.4.0 install, upgrade or sync
  Argo CD sync (or helm upgrade)
    → pre-install/pre-upgrade hooks (PreSync): check ServiceAccount, Role, RoleBinding, then check Job
      → wait up to 5m for the DaemonSet
      → DaemonSet has hostPath /var/log/pods?  no, or no DaemonSet → hook fails, sync stops, Promtail still runs
    → chart resources applied: Promtail pruned; override ConfigMap exporters-only
    → post-install/post-upgrade hook: rollout Job → wait for DaemonSet, rollout restart, rollout status

Production: the reference deployment move (step 3)
  lgtm-pack 0.3.2 with defaults → relay.yaml pins logs receivers; Promtail still ships
  nic deploy --regen-apps with the new NIC, before or after → filelog defined, unused; direct route, nodes/metrics
    → RUNBOOK repairs: Envoy access-log block, EFS policy
  cutover: commit promtail.enabled: false → Promtail pruned; relay.yaml exporters-only; rollout hook restarts the collector
    → filelog joins the logs pipeline                        [gap: the collector restart]
    → measure; abort on any loki_discarded_samples_total increase, collector memory within 20% of its limit,
      or otelcol_exporter_send_failed_log_records increasing → rollback: promtail.enabled: true
  later: lgtm-pack 0.4.0, promtail.enabled: false still in the values

Test: lgtm-pack CI and Tilt (0.4.0)
  k3d → helm install opentelemetry-collector (chart version and values from the committed fixture, local provider) in monitoring
    → helm install lgtm-pack → check Job passes against the real DaemonSet
      → pod prints a marker line → Loki query finds it once
```

### Component trees and DI

Composition is values layering, earliest first, later wins:

```text
NIC cluster provider → InfraSettings.KubeletDirectScrape → TemplateData
  → base.yaml template rendered                    presets, security context, tolerations, RBAC and scrape route
collector chart 0.143.0 defaults
  ← rendered base.yaml
    ← values/opentelemetry-collector/overlays/*.yaml   operator's seam (ADR-0014): preset off, route switch
      = rendered collector ConfigMap and DaemonSet
        ← relay.yaml from opentelemetry-collector-overrides at start-up   pack's seam (ADR-0008):
                                                       exporters; in 0.3.2 with Promtail on, also logs receivers

nebari-lgtm-pack chart
  ├─ loki, tempo, grafana, kube-state-metrics, prometheus-node-exporter   always
  ├─ mimir-distributed          condition mimir-distributed.enabled
  ├─ promtail                   0.3.2: condition promtail.enabled; 0.4.0: gone
  ├─ templates/promtail-rbac    0.3.2: rbac.promtail.create and promtail.enabled; 0.4.0: gone
  ├─ templates/otel-collector-config-patch   otelCollectorOverrides.enabled
  │    ├─ override ConfigMap    0.3.2: logs receivers pinned while promtail.enabled
  │    ├─ check hook (pre)      0.4.0: unless requireContainerLogs is false
  │    └─ rollout hook (post)   unchanged
  └─ templates/NOTES.txt        0.4.0: message when otelCollectorOverrides.enabled is false
```

Seams used for substitution: the provider capability (NIC tests render both routes), the overlay directory (operators and the reference deployment trial), the override ConfigMap (lgtm-pack), `promtail.enabled` (0.3.2), `otelCollectorOverrides.daemonSetName` (CI points the hooks at its own DaemonSet), and `otelCollectorOverrides.requireContainerLogs`.

### Test approach and seams
| Boundary | Seam | Real/fake | Level | Proves |
|---|---|---|---|---|
| lgtm-pack 0.3.2 render | `promtail.enabled` | real `helm template` | render (`assert-rendering.sh`) | Off: no Promtail objects, role or binding, override exporters-only. Null (`--set promtail.enabled=null`): role, binding and pin present. Default: same output as 0.3.1 apart from `logs.receivers: [otlp]`, with the Grafana password pinned; no pipeline sets processors (journey 8) |
| lgtm-pack 0.3.2 with a NIC that has `filelog` | override ConfigMap | real collector from the reference deployment trial overlay | narrated, the reference deployment, before the cutover | With Promtail on and the preset on, a marker line appears once, not twice; the collector starts with `filelog` defined and unused. This is all the pre-cutover trial can show: the pin keeps `filelog` out of the pipeline |
| The reference deployment cutover | `promtail.enabled` (also the rollback) | real | narrated, the reference deployment | With Promtail off and `filelog` on: label names, Loki received bytes, no increase in `loki_discarded_samples_total`, collector memory more than 20% under its limit, `otelcol_exporter_send_failed_log_records` flat, journey 3's counter. Any abort criterion met: set `promtail.enabled: true` |
| lgtm-pack 0.4.0 render | chart values | real `helm template` | render (`assert-rendering.sh`) | No object named `*promtail*`, no `nodes/proxy` rule, leftover `promtail.*` values render cleanly; the check Job renders by default and with `requireContainerLogs` null, and not with `false`; `NOTES.txt` text appears only with the override disabled; the Loki config carries the pinned resource-attribute list, also when a values file sets other `limits_config` keys (journey 7) |
| Pre-upgrade check | `otelCollectorOverrides.daemonSetName` and `otelCollectorOverrides.requireContainerLogs` | fake: stub DaemonSet without the mount; real: collector DaemonSet | cluster (k3d, `test.yaml`) | Upgrading 0.3.x to 0.4.0 against the stub stops with a clear message and Promtail is still running; with no DaemonSet it waits and then fails with the same message; it passes with `requireContainerLogs: false` and against the real collector |
| lgtm-pack to NIC collector | override ConfigMap; the committed fixture of NIC's collector values | real collector chart, real Loki | cluster (k3d, `test.yaml`); the same fixture under Tilt | A marker line from a pod reaches Loki once with the new labels |
| NIC `base.yaml` content | `KubeletDirectScrape` in `TemplateData` | real template, rendered both ways | Go unit, table-driven (`pkg/argocd`) | Both routes: preset and checkpoints on, explicit security context, two tolerations, no `insecure_skip_verify`. Direct: `nodes/metrics`, no `nodes/proxy`, node IP target. Proxy: today's rules and jobs |
| NIC provider capability | each provider's `InfraSettings` | real provider code | Go unit, table-driven (provider packages) | `aws`, `azure`, `hetzner` report direct; `local`, `gcp`, `existing` do not |
| NIC collector on a cluster | deployed cluster through `$KUBECONFIG` | real: the reference deployment for AWS by hand; `deployment-tests.yml` jobs for Azure and Hetzner (dispatched, not on pull requests) | user journey (pytest, ADR-0017) | Secrets denied; `nodes/proxy` denied on a direct-route cluster; a kubelet metric is scraped |
| NIC overlays | `values/opentelemetry-collector/overlays/*.yaml` | real `helm template` of the collector chart with rendered base plus overlay | render, in the NIC PR | Preset-off overlay removes `filelog` and the hostPaths; each route overlay yields the other route's jobs and rules |
| The reference deployment end state | the live cluster | real | narrated journeys 1-6, 10 | Logs once per line, no loss on restart, dashboards have data, permissions denied |
| Docs: upgrade and bring-your-own collector | k3d | real | narrated journeys 9, 11 | The documented steps work as written |

### Rollout

none (rationale: each step ships a complete state; the switch is a migration aid removed in 0.4.0)

## Design Risks

| Assumption | Why it is risky | Cheapest check |
|---|---|---|
| The kubelet's serving certificate verifies against the service account CA at the node IP on AWS, Azure and Hetzner | A provider that fails must fall back to the proxy route before the NIC change merges; Azure and Hetzner have not been looked at yet | From a pod on the reference deployment, and in the Azure and Hetzner `deployment-tests.yml` clusters: `curl --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt -H "Authorization: Bearer $(cat /var/run/secrets/kubernetes.io/serviceaccount/token)" https://$HOST_IP:10250/metrics` |
| Collector pods can reach node port 10250 under NIC's NetworkPolicy work (#801) and each cloud's node firewall | It is a network path nothing uses today; NIC chose the proxy route to avoid depending on it | The same `curl` on the reference deployment, which already runs the #801 branch, and on the Azure and Hetzner test clusters |
| Setting `logs.receivers: [otlp]` in the override removes `filelog` from the pipeline and the collector still starts | It rests on list replacement across `--config` files and on the collector accepting a defined, unused `filelog` receiver with `file_storage` on. If either is wrong, 0.3.2 on a new NIC double-ships or crash-loops the collector | On k3d or the reference deployment trial: collector chart with the preset on plus a `relay.yaml` holding that line; pods Ready; one marker line in Loki with Promtail on |
| NIC's logs pipeline never has a receiver besides `otlp` and `filelog` while 0.3.2 with Promtail on is in use | The pin would drop it without an error | `git -C ../nebari-infrastructure-core grep -n -A3 'logs:' origin/main -- pkg/argocd/templates/values/opentelemetry-collector/base.yaml` at the NIC release; say so in ADR-0008 |
| A first install before NIC's collector exists fails in a way people understand | The check waits 5 minutes for the DaemonSet and then fails; with the `monitoring` namespace missing Helm fails earlier with its own error, which does not mention the opt-out. Under Argo CD the retry policy decides whether a later sync recovers | On k3d: install 0.4.0 with no `monitoring` namespace, and with the namespace but no DaemonSet; read both errors and add the namespace case to the docs' troubleshooting |
| A failed pre-upgrade hook leaves Promtail running under Argo CD | The design relies on Argo CD treating the Helm pre-upgrade hook as PreSync and not applying or pruning anything after it fails | On k3d with Argo CD, or on the reference deployment with a scratch app: sync 0.3.x to 0.4.0 against a DaemonSet without the mount; Promtail pods still Running |
| Loki turns the collector's resource attributes into `k8s_namespace_name`, `k8s_pod_name`, `k8s_container_name` and stays under its label limits | Journey 4 and the upgrade docs depend on exact names; a rejected push loses lines without an error in Grafana. The pre-cutover trial cannot show it, because the pin keeps `filelog` out of the pipeline | At the reference deployment cutover: query `{k8s_namespace_name="monitoring"}`; read the collector log for rejected pushes. On k3d earlier: the committed fixture with lgtm-pack and Promtail off |
| Loki's ingestion rate limit has room for the OTLP path | OTLP lines carry more metadata than Promtail's (file path, attributes), so the same logs are more bytes; discarded lines are silent | At the reference deployment cutover compare Loki received bytes before and after, `loki_discarded_samples_total` by reason, and the collector's `otelcol_exporter_send_failed_log_records`. Any increase in discards or send failures is an abort: set `promtail.enabled: true`, then raise `ingestion_rate_mb` or drop `include_file_path` |
| The collector stays inside 512Mi and 250m with `filelog` on | `memory_limiter.limit_mib` is 512, the same as the container limit, so the limiter cannot act before an OOM kill | `kubectl top pod` on the reference deployment's busiest node at the cutover; within 20% of the limit is an abort (`promtail.enabled: true`), then lower `limit_mib` or raise the limit |
| A collector restart loses no lines | Checkpoints cover file offsets, not batches already read and waiting to be exported when the pod stops | Journey 3's counter pod after the reference deployment cutover, with one restart from `kubectl rollout restart` and one from an lgtm-pack sync |
| uid 0 with every capability dropped can read `/var/log/pods` on every provider | True on EKS, where the files are `root:root`. On a node with another owner, a root process without `DAC_READ_SEARCH` cannot read them | `kubectl exec` into the collector on kind and on each provider the plan validates: `ls -ln /var/log/pods` and `head -c1` of one log file |
| The collector image runs with a read-only root filesystem | Nothing in NIC sets it today; a write outside the mounted folders would stop the collector from starting | The pre-cutover trial overlay (this does not need `filelog` in the pipeline): pods reach Ready and `kubectl logs` shows no write error |
| Making `base.yaml` provider-dependent breaks no other reader of the raw file | NIC tests read the embedded file as text today, and the reference deployment's copy is compared with NIC's by hand | `git -C ../nebari-infrastructure-core grep -n -e 'opentelemetry-collector/base.yaml' origin/main -- pkg tests` and move each hit to the rendered output |
| No dashboard panel depends on the `instance` label of cAdvisor or kubelet series | The four Kubernetes Views dashboards are fetched by id at deploy time, so the repo cannot be searched for it | Before and after the NIC change on the reference deployment: open the Pods and Namespaces dashboards and compare panels (journey 5) |
| The committed fixture still matches what NIC ships | It is a copy; NIC can change `base.yaml` after the pin and lgtm-pack CI keeps passing against the old one | Run the regenerate script against the NIC release tag before each lgtm-pack release and read the diff |
| Every cluster on lgtm-pack 0.3.1 or older moves to 0.3.2 or later before it gets the new NIC | The preset puts `filelog` in `logs` for every pack version, and only 0.3.2 and later keep it from doubling Promtail. The guard is a release note; doubled ingest can hit Loki's rate limit and drop lines | Before the NIC release: check the lgtm-pack version on the reference deployment, the lgtm-pack#35 cluster and another known deployment |
| The chart's explicit resource-attribute list changes no label on streams that exist today | It replaces Loki's built-in list for every OTLP stream. The list and key layout were read from Loki's source at `v3.6.5`, not run; a missing attribute silently drops a label that saved queries use. The copy also has to be redone on purpose when the Loki subchart is bumped | On k3d: push one OTLP log before and after the change and compare `logcli series` output; in the render test, compare the list with the pinned Loki version's source when the subchart version changes |
| A connector-fed pipeline in the override works with NIC's merge and image, as the contract now says | The claim rests on a `components` listing of the image; no such pipeline has been run through the two-file merge | When tapas#351 starts, not here: collector chart with the fixture plus a `relay.yaml` holding the routing example; pods Ready |
| NIC#687 does not land in the middle of the NIC PR | Both rewrite the same scrape jobs in `base.yaml` | `gh pr list -R nebari-dev/nebari-infrastructure-core --search 687` before starting the NIC step |

## Journeys

| # | Item | Proof | Check method | Evidence |
|---|------|-------|--------------|----------|
| 1 | Container logs from every namespace reach Loki on NIC with lgtm-pack 0.4.0, and Promtail isn't installed | Loki query of line counts per namespace over 5m lists every namespace with running pods; `kubectl get ds -A` shows no Promtail | narrated: the reference deployment, Loki port-forward, `count_over_time` by namespace query plus `kubectl` output | |
| 2 | Each log line arrives once | A unique marker line written by a test pod appears exactly once in Loki | narrated: `kubectl run` echoing a UUID, Loki query count equals 1 | |
| 3 | A collector restart loses no lines | A test pod writes a numbered line every second; restart the collector DaemonSet; every number appears in Loki with none missing | narrated: counter pod, `kubectl rollout restart`, Loki query and gap check | |
| 4 | Logs can be filtered by namespace, pod and container with the new label names, and the docs show how | `{k8s_namespace_name="x", k8s_pod_name="y", k8s_container_name="z"}` returns that container's lines; the docs contain the query | narrated: Loki query output plus docs `grep` | |
| 5 | Kubernetes Views dashboards still show cAdvisor and kubelet data | `container_cpu_usage_seconds_total` and `kubelet_running_pods` have current samples for every node in Mimir; Pods dashboard panels render data | narrated: Mimir query per node plus Grafana panel screenshot | |
| 6 | On direct-route providers NIC's collector cannot use `nodes/proxy` or read Secrets; on proxy-route providers (`local`, `gcp`, `existing`) it cannot read Secrets and the docs say it keeps `nodes/proxy` | On the reference deployment (direct), `kubectl auth can-i get nodes --subresource=proxy` and `get/list secrets` answer `no` for the collector service account; on a proxy-route render, the ClusterRole has `nodes/proxy` and no Secrets rule, and the NIC docs name the three providers | narrated: `can-i` transcript on the reference deployment; automated: NIC render tests for both routes | |
| 7 | lgtm-pack 0.4.0 renders no `nodes/proxy` and no Promtail objects | `assert-rendering.sh` fails on any `nodes/proxy` rule and on any object whose name contains `promtail` | automated: `chart/tests/assert-rendering.sh` | |
| 8 | On 0.3.2, `promtail.enabled: false` removes Promtail and its role; the default renders as 0.3.1 does, except the `relay.yaml` logs receivers pin | Render with the switch off has no Promtail objects and an exporters-only override; default render matches 0.3.1 apart from chart version labels and `service.pipelines.logs.receivers: [otlp]` in `relay.yaml` | automated: new `assert-rendering.sh` cases plus a rendered-output `diff` between 0.3.1 and 0.3.2 with the Grafana password pinned | |
| 9 | Upgrade from 0.3.1 to 0.4.0 following the docs works; a short gap during the upgrade is fine | Following the upgrade section step by step on k3d (0.3.1 to 0.4.0 with NIC's collector config) ends with logs flowing and no Promtail | narrated: k3d transcript of each documented step plus Loki query | |
| 10 | On NIC without lgtm-pack, the collector reads logs without printing each line again, and stays within its limits | Collector stdout shows only `basic` summaries, not log bodies; `kubectl top` shows it below its 512Mi and 250m limits on the reference deployment and kind | narrated: collector log excerpt plus `kubectl top pod` | |
| 11 | Docs explain how to send logs to the pack's Loki without NIC | The docs section exists and its example collector config gets logs into Loki on a plain k3d cluster | narrated: apply the documented config on k3d, Loki query | |

## Architect Questions

The user accepted every architect pick on 2026-12-18, kept the four-step order, and asked for the challenges and riskiest assumptions to be handled as plan work.

| # | Item | Answer |
|---|---|---|
| Q1 | Scale | `full` |
| Q2 | How 0.4.0 keeps the "no silent log loss" anti-goal: docs only, render-time acknowledgment, or a rollout-hook check that NIC's collector mounts `/var/log/pods` | Rollout-hook check that fails the sync when the collector DaemonSet does not mount `/var/log/pods`, with an opt-out value for bring-your-own collectors |
| Q3 | NIC log collection default and double ingestion on other clusters | NIC defaults the preset on; NIC release notes tell lgtm-pack users to set `promtail.enabled: false` first; a documented overlay turns the preset off |
| Q4 | Order inside the reference deployment step | `promtail.enabled: false` first, then the NIC upgrade (a short gap is allowed; doubles are not) |
| Q5 | How the reference deployment receives the NIC change | `nic deploy --regen-apps` for the final state, repairing the Envoy access-log block and EFS deny per the RUNBOOK; a temporary the reference deployment overlay is allowed as an early trial |
| Q6 | Which NIC the reference deployment moves to | Land the collector change on NIC `main`; rebase the #801 branch for the reference deployment if #801 has not merged by then |
| Q7 | Fallback when the kubelet certificate cannot be verified | Direct scraping is the base; a documented NIC overlay restores the proxy route and `nodes/proxy` for clusters that need it. `insecure_skip_verify` is ruled out |
| Q8 | The NIC-to-pack contract for container logs | Add "the base logs pipeline includes container logs" to NIC ADR-0008's contract surface, with a `writer_test.go`-style assertion on `base.yaml`; update the reference deployment's "OTLP endpoint" row in `docs/architecture/contracts.md` |
| Q9 | Leftover `promtail.*` and `rbac.promtail.create` values in 0.4.0 | Ignored silently; removed keys listed in the upgrade docs. `rbac.defaultsLoaded` stays |
| Q10 | How Program Design records `promtail.enabled` | A `new` chart-value contract with Rollout `none (rationale: each step ships a complete state; the switch is a migration aid removed in 0.4.0)` |
| Q11 | Control-plane node coverage | Add the two control-plane tolerations in this NIC change; the rest of NIC#687 stays out of scope |
| Q12 | lgtm-pack test seam for "logs arrive" | In the 0.4.0 step, CI installs the real collector chart with NIC's `base.yaml` at a pinned NIC ref and queries Loki for a marker line |
| Q13 | NIC test seam for RBAC and scrape changes | Both: YAML assertions on `base.yaml` in `pkg/argocd`, and a user-journey test on kind (ADR-0017) running `can-i` and checking a kubelet metric |
| Q14 | Checkpoint directory | Accept the preset's `/var/lib/otelcol` and document that it survives reboots and is not removed on uninstall |
| Q15 | Step order versus the double-ingestion anti-goal | Resolved by Q3 and Q4 |
| Q16 | NIC ADR-0010 hardened mode forbids hostPath and the debug exporter | Note in the NIC PR that the hostPath reader needs an exemption when #480 lands; record as a deviation from ADR-0010 |
| Q17 | Explicit security context and file ownership | The explicit context restates uid and gid 0; file ownership is checked on each provider the plan validates, not assumed from EKS |
| Q18 | `K8S_NODE_IP` source | Comes from `kubernetesAttributes` in daemonset mode (`_pod.tpl:57-67`); no new preset, `nodes/stats` not implied |
| Q19 | Journey 8's diff and the random Grafana password | The check pins the password (`--set grafana.adminPassword=...`) or filters it |
| Q20 | Journey 9 needs NIC's collector on k3d | The Q12 fixture provides it |
| Q21 | Overlap with the local NIC#687 worktree | Whichever lands second rebases; share the typed `base.yaml` test helper if #687 lands first |
| Q22 | Kubelet serving certificate verifies against the service account CA at the node IP | Plan work: early check with `curl --cacert` from a pod on kind and on the reference deployment |
| Q23 | Pods reach node port 10250 under #801 NetworkPolicy and the EKS security group | Plan work: same check on the reference deployment |
| Q24 | Loki derives the expected labels and stays under label limits | Plan work: temporary the reference deployment overlay trial, Loki query, collector log check for rejected pushes |
| Q25 | Collector stays inside 512Mi and 250m with `filelog` on; `memory_limiter` equals the container limit | Plan work: measure during the trial; lower `memory_limiter` below the container limit if needed |
| Q26 | In-memory batches lost on restart despite checkpoints | Plan work: journey 3 counter test during the trial, including a restart triggered by an lgtm-pack sync |
| Q27 | Simpler alternative: skip the 0.3.2 switch | Rejected; keep the four-step order |
| Q28 | Name and default of the rollout-hook opt-out value (architect OPEN item) | `otelCollectorOverrides.requireContainerLogs`, default `true`; `false` skips the check |
| Q29 | Review F1: the 0.4.0 check runs post-upgrade, after Promtail is pruned | Move the check, with its own SA, Role and RoleBinding at lower hook weights, to a separate `pre-install,pre-upgrade` hook Job (Argo CD PreSync) so a failed check aborts the sync while Promtail still runs; the restart stays in the post hook; the Role does not grow |
| Q30 | Review F2 and builder Q1/Q2: direct kubelet scraping on providers whose kubelet certificates do not verify | NIC chooses the scrape route per provider in templated `base.yaml`: direct on `aws`, `azure`, `hetzner` once verified (the reference deployment, and `deployment-tests.yml` jobs for Azure and Hetzner; user accepted the cloud cost); proxy route with `nodes/proxy` on `local`, `gcp` and `existing`; a documented overlay switches routes. The Go invariant becomes "no `nodes/proxy` for direct-route providers", and lgtm-pack CI renders `base.yaml` for a named provider. The NIC test seam description is corrected: journeys run by hand against a kubeconfig, CI runs only render and unit tests |
| Q31 | Review F3: double ingestion when NIC is upgraded before Promtail is turned off | While `promtail.enabled` is true, 0.3.2's override also sets `service.pipelines.logs.receivers: [otlp]`; when false, the override is exporters-only again. Processors are untouched (issue #30 stays fixed). Journey 8's "renders as 0.3.1" allows this one expected `relay.yaml` difference. NIC's release note says to move lgtm-pack to 0.3.2 first. Supersedes the release-note part of Q3 and the ordering constraint in Q4 |
| Q32 | Review F4: `--reuse-values` leaves `requireContainerLogs` unset | The template treats unset as true (`ne ... false`); a render case with the key null shows the check still runs |
| Q33 | Review F5: Chart.lock out of sync after adding `condition:` | Regenerate and commit `chart/Chart.lock` in the 0.3.2 change and list it in the layout |
| Q34 | Review F6: rollback from 0.4.0 to 0.3.2 brings Promtail back | The reference deployment keeps `promtail.enabled: false` through 0.4.0 and removes it in a later cleanup |
| Q35 | Review F7: installs with `otelCollectorOverrides.enabled: false` lose logs silently | 0.4.0 adds `chart/templates/NOTES.txt` printing, when the override is disabled, that the chart ships no container log collector, with a link to the bring-your-own-collector docs |
| Q36 | Review F8: Loki ingestion rate limit on the OTLP path | The reference deployment trial also compares Loki received bytes, `loki_discarded_samples_total` by reason and the collector's `otelcol_exporter_send_failed_log_records`; raise `ingestion_rate_mb` in lgtm-pack's Loki values or drop `include_file_path` if the margin is thin |
| Q37 | Builder Q3: does 0.4.0 wait for a tagged NIC release | Yes; the upgrade docs and the check's failure message name that NIC version. The reference deployment may run NIC `main` before then (safe with Q31) |
| Q38 | Builder Q4: local dev (Tilt on k3d) without Promtail | Tilt deploys NIC's collector from the same pinned `base.yaml` fixture CI uses (Q12); `local-development.md` updated accordingly |
| Q39 | Architect OPEN: NIC field for the per-provider route | `cluster.InfraSettings.KubeletDirectScrape bool`; zero value means the proxy route, so `local`, `gcp`, `existing` need no code |
| Q40 | Architect OPEN: how lgtm-pack CI and Tilt get NIC's rendered collector values | A committed fixture in lgtm-pack holding NIC's collector values rendered for `local` (proxy route, works on k3d), regenerated by a small script from a pinned NIC ref; the mechanism the script uses to render is left to the builder |
| Q41 | Architect OPEN: pre-upgrade check when the collector DaemonSet or `monitoring` namespace does not exist yet | Wait up to 5 minutes for the DaemonSet, as the post hook does, then fail with a message naming `otelCollectorOverrides.requireContainerLogs: false` as the opt-out |
| Q42 | Architect deviation: `assert-rendering.sh:84-95` exporters-only assertion | User approved the requirement change: in 0.3.2 the assertion requires exporters only, except `logs.receivers: [otlp]` exactly when `promtail.enabled` is true; in 0.4.0 it returns to exporters only on all pipelines |
| Q43 | Journeys 6 and 8 no longer matched the design | User approved the reworded rows now in `## Journeys` (6: split by route; 8: allows the one `relay.yaml` difference) |
| Q44 | Review round 2 F1: preset puts container logs in `logs`, which every lgtm-pack 0.3.x routes to Loki | Keep the preset (long-term maintainability); accept the temporary duplicate exposure for lgtm-pack 0.3.1 and older with the new NIC; release note and upgrade docs say to move to 0.3.2+ first. No hand-written NIC pipeline |
| Q45 | Review round 2 F2: `promtail.enabled` unset under `--reuse-values` | Templates gated on the switch (`promtail-rbac.yaml`, the `relay.yaml` receivers pin) use `ne .Values.promtail.enabled false`, matching the condition's nil-as-enabled behaviour; a `--set promtail.enabled=null` render case asserts the role, binding and pin are present |
| Q46 | Review round 2 F3: the reference deployment trial cannot measure with the pin in place | The reference deployment cutover (Promtail off, `filelog` on) is the measurement, with written abort criteria (any `loki_discarded_samples_total` increase, collector memory within 20% of its limit, `otelcol_exporter_send_failed_log_records` increasing) and a written rollback (`promtail.enabled: true`). The pre-cutover trial keeps only the "marker once with Promtail on" check |
| Q47 | Review round 2 F4: Loki label names come from Loki's defaults | lgtm-pack sets `loki.loki.limits_config.otlp_config.resource_attributes` explicitly with a render test; upgrade docs map `service_name`, `app`, `job` as well |
| Q48 | Review round 2 F5: node access on NIC clusters without lgtm-pack | Anti-goal reworded to clusters where Promtail ran; the no-pack case is an accepted cost recorded in the NIC PR |
| Q49 | tapas#351 audit routing | Program Design's override contract states that connector-fed pipelines defined only in the override are allowed, with the routing example, and points at tapas#351; no routing is built here |
| Q50 | Architect OPEN: the explicit Loki resource-attribute list, its key layout, and which release carries it | Loki 3.6.5's built-in `DefaultOTLPResourceAttributesAsIndexLabels` verbatim (`pkg/loghttp/push/otlp_config.go:55-74` at `v3.6.5`: service.name, service.namespace, service.instance.id, deployment.environment, deployment.environment.name, cloud.region, cloud.availability_zone, k8s.cluster.name, k8s.namespace.name, k8s.pod.name, k8s.container.name, container.name, k8s.replicaset.name, k8s.deployment.name, k8s.statefulset.name, k8s.daemonset.name, k8s.cronjob.name, k8s.job.name), so no existing stream changes. Layout: `limits_config.otlp_config.resource_attributes: {ignore_defaults: true, attributes_config: [{action: index_label, attributes: [...]}]}` (`otlp_config.go:43,128-130,159-160`). Ships in 0.4.0. Note: round 2 F4's concern that `k8s.pod.name` is not a default label was wrong; pinning still guards against a later Loki bump changing the defaults |

## Review Decisions

The user accepted every recommendation on 2026-12-18.

| Finding | Severity | Block | Decision | Reason |
|---|---|---|---|---|
| F1 post-upgrade check reports loss after the fact | major | yes | fix | Pre-upgrade hook aborts the sync before Promtail is pruned (Q29) |
| F2 direct scraping fails on kind; no CI seam | major | yes | fix | Per-provider route in NIC's templated `base.yaml`; verify AWS, Azure, Hetzner (Q30) |
| F3 double ingestion relies on release notes | major | no | fix | 0.3.2 override pins logs receivers to `[otlp]` while Promtail is on (Q31) |
| F4 `--reuse-values` skips the check | major | no | fix | Unset treated as true, with a null render case (Q32) |
| F5 Chart.lock out of sync | minor | no | fix | Regenerate and commit the lock (Q33) |
| F6 rollback double ingestion | minor | no | fix | Keep `promtail.enabled: false` in the reference deployment through 0.4.0 (Q34) |
| F7 silent loss without the override | minor | no | fix | NOTES.txt message (Q35) |
| F8 Loki rate limit on OTLP | minor | no | fix | Add discard and send-failure metrics to the trial (Q36) |

### Round 2

The user decided on 2026-12-18.

| Finding | Severity | Block | Decision | Reason |
|---|---|---|---|---|
| F1 preset puts container logs in `logs`; 0.3.1 clusters double | major | yes | accept risk | Long-term maintainability: keep the upstream preset; the exposure is temporary, needs lgtm-pack older than 0.3.2, and affects known clusters (Q44) |
| F2 `promtail.enabled` unset under `--reuse-values` | major | yes | fix | Nil counts as enabled, with a null render case (Q45) |
| F3 the reference deployment trial measures nothing with the pin | major | no | fix | The cutover is the measurement, with abort criteria and rollback (Q46) |
| F4 Loki label names from Loki defaults | minor | no | fix | Chart sets `otlp_config.resource_attributes` (Q47) |
| F5 node access on clusters without lgtm-pack | minor | no | fix | Reword anti-goal, record accepted cost (Q48) |
