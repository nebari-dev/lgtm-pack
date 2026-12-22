---
title: Configuration
description: Values reference for the Nebari LGTM Pack Helm chart.
---

The chart wraps upstream Grafana Labs charts, so most of its surface is pass-through. This
page covers the values this chart *owns*; anything under a subchart key belongs to that
subchart's own documentation.

## Subchart pass-through

| Key | Chart | Version | Upstream values |
|---|---|---|---|
| `grafana.*` | grafana-community/grafana | 15.5.0 | [values](https://github.com/grafana-community/helm-charts/tree/main/charts/grafana) |
| `loki.*` | grafana-community/loki | 22.6.0 | [values](https://github.com/grafana-community/helm-charts/tree/main/charts/loki) |
| `lokiAudit.*` | grafana-community/loki (the audit Loki, with `audit.enabled`) | 22.5.0, image pinned to the shared Loki's (3.7.11) | [values](https://github.com/grafana-community/helm-charts/tree/main/charts/loki) |
| `tempo.*` | grafana-community/tempo | 3.2.2 | [values](https://github.com/grafana-community/helm-charts/tree/main/charts/tempo) |
| `mimir-distributed.*` | grafana/mimir-distributed | 6.2.3 | [values](https://github.com/grafana/mimir/tree/main/operations/helm/charts/mimir-distributed) |
| `promtail.*` | grafana/promtail | 6.17.1 | [values](https://github.com/grafana/helm-charts/tree/main/charts/promtail) |
| `kube-state-metrics.*` | prometheus-community/kube-state-metrics | 9.2.0 | [values](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-state-metrics) |
| `prometheus-node-exporter.*` | prometheus-community/prometheus-node-exporter | 6.0.1 | [values](https://github.com/prometheus-community/helm-charts/tree/main/charts/prometheus-node-exporter) |
| `mimir.*` | *this chart* | — | monolithic mode, below |

## `audit`: the audit Loki

Off by default. With `audit.enabled: true` the chart deploys a second single-binary Loki
that holds only audit events: a year of retention, no deletion on request, a persistent
volume it cannot render without, and a NetworkPolicy that admits only the audit collector
(`audit.lokiAccess.collector`) and the gateway's proxy (`audit.lokiAccess.gateway`). Its
settings are under `lokiAudit.*`; Grafana gets no data source for it.

| Value | Default | Purpose |
|---|---|---|
| `audit.enabled` | `false` | Render the audit Loki and its NetworkPolicy, and with `audit.sources` the audit collector. |
| `audit.lokiAccess.collector` | pods `app.kubernetes.io/name: audit-collector` of this release | NetworkPolicy peer that may write (port 3100). |
| `audit.lokiAccess.gateway` | Envoy Gateway's proxies in `envoy-gateway-system` | NetworkPolicy peer that may read (port 3100). |
| `audit.sources` | `[]` | The applications that may send audit events: `{namespace, app, format, port}` each. With none, the audit collector is not rendered. |
| `audit.collector.image` | `docker.io/otel/opentelemetry-collector-k8s:0.167.0` | The audit collector's image (`repository`, `tag`). |
| `audit.collector.resources` | requests 50m CPU and 64Mi, limit 256Mi | The audit collector's container resources. |
| `audit.collector.initContainers` | `wait-for-network-policy`, busybox `sleep 10` | Run before the collector listens, so its NetworkPolicy applies first. |

The audit Loki's pod first waits in the init container `wait-for-network-policy`, so its
NetworkPolicy applies before Loki listens. Its image is `docker.io/library/busybox:1.37.0`,
pulled by tag from Docker Hub; for a mirrored or air-gapped install, override
`lokiAudit.singleBinary.initContainers` and `audit.collector.initContainers` (each the whole
list, with the `image` of that entry pointing at your registry).

To turn it on during an upgrade, use `helm upgrade --reset-then-reuse-values` (or pass
your values file): with `--reuse-values` the release's old values have none of
`lokiAudit`'s defaults, and the render fails.

### `audit.sources`: who may send audit events

Each entry gives one application its own port on the audit collector, a DaemonSet with the
Service `<release>-audit-collector`. Only pods in the entry's namespace may reach that port,
and every event that arrives there gets the entry's `app` as its name, whatever the sender
says. The application sends events in the
audit event format (version 1, defined by [Tapas](https://github.com/nebari-dev/tapas)) over OTLP/HTTP to
`http://<release>-audit-collector.<release namespace>:<port>/v1/logs`.

```yaml
audit:
  enabled: true
  sources:
    - namespace: tapas   # where the application's pods run
      app: tapas         # its name in the audit log
      format: v1         # the audit event format, over OTLP
      port: 4318         # its own port; the application's export URL names the same one
```

The render fails when an `app` or `namespace` is not a DNS label, an `app` is listed twice, two
entries share a port, a port is not from 1024 to 65535 or is the collector's own 8888 or
13133, or a `format` is not `v1` (Keycloak's events come in a later version).

The collector drops an event that breaks one of the format's rules and still answers with
success. It logs one line per drop naming `debug/<app>.<rule>`, with no field value, and
counts it as `otelcol_exporter_sent_log_records{exporter="debug/<app>.<rule>"}` on port 8888
of its pod. An attribute given twice breaks its field's rule, as a list does, and an empty
optional text field counts as absent. It does not batch or queue, so a sender gets the audit
Loki's own answer.

No event field value appears in the collector's log, with one exception: when the audit Loki
refuses an event (HTTP 400), the collector logs the refusal as Loki words it, which can name
the refused event's time and its `app`. Its log is not sampled, so every drop has its line.

`chart/tests/audit-collector.sh` runs the rendered config in the collector's image, in Docker,
against the format's test events, a stand-in for the audit Loki and the audit Loki's own image
and config.

## `mimir` — monolithic Mimir

Rendered by this chart, not a subchart. Ignored entirely when
`mimir-distributed.enabled` is true.

| Value | Default | Purpose |
|---|---|---|
| `mimir.enabled` | `true` | Render the single-binary StatefulSet. |
| `mimir.image.repository` | `grafana/mimir` | Image. |
| `mimir.image.tag` | `3.2.7` | Kept in lockstep with the `mimir-distributed` appVersion so both modes run the same release. |
| `mimir.retention` | `30d` | Compactor block retention. Unset would mean keep-forever and unbounded disk growth. |
| `mimir.persistence.size` | `20Gi` | The single data PVC. |
| `mimir.resources` | `{}` | Container resources. |
| `mimir.extraConfig` | `{}` | Deep-merged over the rendered Mimir config. |

See [Mimir deployment modes](/mimir-modes/) for the trade-offs.

## `rbac`: Grafana and Promtail permissions

The subcharts' own roles for these two lead to every Secret in the cluster, so this chart
turns them off and creates narrower ones.

| Value | Default | Purpose |
|---|---|---|
| `rbac.grafana.create` | `true` | Let Grafana read ConfigMaps in every namespace, or only in its own with `grafana.rbac.namespaced: true`. Then also set every enabled `grafana.sidecar.*.searchNamespace` to Grafana's namespace, or the sidecars cannot start. |
| `rbac.promtail.create` | `true` | Let Promtail look up pods, nodes, services and endpoints. |

Set either to `false` to manage that component's RBAC yourself. Set `grafana.rbac.create` or
`promtail.rbac.create` to `true` to go back to the subchart's role, including its access to
Secrets. `grafana.rbac.useExistingRole` and `useExistingClusterRole` need
`grafana.rbac.create: true`.

## `nebariapp` — Nebari integration

| Value | Default | Purpose |
|---|---|---|
| `nebariapp.enabled` | `true` | Render the `NebariApp`. Set false outside Nebari. |
| `nebariapp.hostname` | — | **Required when enabled.** Grafana's external hostname. |
| `nebariapp.keycloakHostname` | — | Required when auth is enabled. |
| `nebariapp.keycloakBasePath` | `""` | `/auth` for legacy Keycloak (< v17). |
| `nebariapp.keycloakRealm` | `nebari` | Realm name. |
| `nebariapp.service.name` | `<release>-grafana` | Backend service. |
| `nebariapp.service.port` | `80` | Backend port. |
| `nebariapp.routing.routes` | `[{pathPrefix: /}]` | Route table. |
| `nebariapp.auth.*` | see below | Keycloak client and Grafana OAuth. |
| `nebariapp.landingPage.*` | disabled | Nebari landing-page tile. |
| `nebariapp.additionalServices` | unset | Expose Loki/Tempo/Mimir push endpoints through the same host. |

Auth defaults: `enabled: true`, `provider: keycloak`, `provisionClient: true`,
`enforceAtGateway: false`, `redirectURI: /login/generic_oauth`, scopes
`openid profile email groups`, groups `admin` and `viewer`.

Full detail, including why gateway enforcement is off and how group membership maps to
Grafana roles, is in [Nebari integration](/nebari-integration/).

## `otelCollectorOverrides` — telemetry routing

| Value | Default | Purpose |
|---|---|---|
| `otelCollectorOverrides.enabled` | `true` | Render the override ConfigMap and rollout hook. |
| `otelCollectorOverrides.namespace` | `monitoring` | Where NIC's collector DaemonSet lives. |
| `otelCollectorOverrides.daemonSetName` | `opentelemetry-collector-agent` | DaemonSet rolled post-install/upgrade. |
| `otelCollectorOverrides.rolloutImage` | `alpine/k8s:1.30.4` | Needs `kubectl`. Community image — override if you require a vetted registry. |
| `otelCollectorOverrides.imagePullPolicy` | `IfNotPresent` | Pull policy for the rollout Job. |

See [OpenTelemetry collector wiring](/otel-collector/).

## `promtail`: the log shipper

| Value | Default | Purpose |
|---|---|---|
| `promtail.enabled` | `true` | Deploy Promtail to ship container logs to Loki. `false` removes Promtail, its role and binding, and the logs receivers pin in the [collector override](/otel-collector/#the-rendered-override). Turn it off only once NIC's collector ships container logs: otherwise no container logs reach Loki. Must be a bool: unset or any other value, including the string `"false"`, counts as `true`. Ignored from 0.5.0, which removes Promtail. |

## Values this chart sets on subcharts

These are chart defaults you may want to know about before overriding them.

### Grafana

| Value | Default here | Why |
|---|---|---|
| `grafana.adminUser` | `admin` | Name of the local admin account. |
| `grafana.adminPassword` | unset | Generated when unset. See [below](#grafana-admin-password). |
| `grafana.admin.existingSecret` | `<release>-grafana-admin` | The Secret this chart generates. |
| `grafana.initChownData.securityContext` | adds `DAC_OVERRIDE` | Without it, Grafana with persistent storage cannot restart. |
| `grafana.lifecycleHooks.postStart` | replaces `admin` | Stops Grafana databases from older versions accepting the password `admin`. |
| `grafana.rbac.create` | `false` | The subchart's role can read every Secret in the cluster. This chart grants read access to ConfigMaps only. See [`rbac`](#rbac-grafana-and-promtail-permissions). |
| `grafana.sidecar.*.resource` | `configmap` | Grafana has no permission to read Secrets. |
| `grafana.sidecar.datasources.enabled` | `true` | Picks up the chart's datasource ConfigMap. |
| `grafana.sidecar.datasources.initDatasources` | `true` | Loads datasources before Grafana starts, as a native sidecar (Kubernetes 1.29+). |
| `grafana.sidecar.dashboards.skipReload` | `true` | Grafana polls for dashboards every 30s, so the sidecar does not need the admin password. |
| `grafana.sidecar.dashboards.searchNamespace` | `ALL` | Lets other packs contribute dashboards from their own namespaces. |
| `grafana.sidecar.dashboards.folderAnnotation` | `grafana_folder` | Honors the folder annotation; required with `foldersFromFilesStructure`. |
| `grafana.sidecar.dashboards.provider.foldersFromFilesStructure` | `true` | Without it every dashboard lands in General. |
| `grafana.service.type` | `ClusterIP` | Routing is the `NebariApp`'s job. |
| `grafana.image.tag` | `{{ .Chart.AppVersion }}` (13.4.0) | The subchart's appVersion without the `-distroless` suffix of its default: the admin password hook needs a shell. A newer tag is allowed, an older one fails the chart tests. |
| `grafana.envFromConfigMaps` | `grafana-oauth-config` (optional) | Injects the OAuth environment when Keycloak is configured. |

#### Grafana admin password

The chart generates a random password into the Secret `<release>-grafana-admin` and keeps it
across `helm upgrade`. Under Argo CD, also use the `ignoreDifferences` settings in
[Deploying on Nebari](/deployment/).

To manage it yourself, create a Secret with the keys `admin-user` and `admin-password` and
name it:

```yaml
grafana:
  admin:
    existingSecret: my-grafana-admin
```

The password in the Secret is only the *initial* one: Grafana reads it when it creates its
database. After that, change it in the Grafana UI. Without `grafana.persistence`, a new pod
creates a new database and goes back to the Secret's password.

After a UI change, the datasource sidecar can no longer ask Grafana to reload. Restart the
Grafana pod to apply datasource changes. Dashboards still update on their own. Each
datasource edit is also one failed login for the admin, and Grafana blocks a login name for
up to five minutes after five failures.

To read the generated password:

```bash
kubectl -n monitoring get secret lgtm-pack-grafana-admin \
  -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

A password changed in the UI is not written back to the Secret, and Grafana stores only a
hash, so it cannot be read back. Save it in a password manager. If it is lost, reset it to
the Secret's value:

```bash
kubectl -n monitoring get secret lgtm-pack-grafana-admin \
  -o jsonpath='{.data.admin-password}' | base64 -d |
  kubectl -n monitoring exec -i deploy/lgtm-pack-grafana -c grafana -- \
  grafana cli --homepath /usr/share/grafana admin reset-admin-password --password-from-stdin
```

The password `admin` is never accepted. The chart refuses to render with it, and Grafana
refuses to start if your own Secret holds it.

A `postStart` hook replaces `admin` in databases that older chart versions created. Setting
your own `grafana.lifecycleHooks.postStart` removes that check. When the password is not
`admin`, the check is one failed login for the admin, so each pod runs it at most once every
five minutes.

### Loki

Monolithic (single-binary) mode, one replica, `auth_enabled: false`, replication factor 1, TSDB schema
v13 on filesystem storage, 10Gi PVC. The read, write, backend, gateway, chunks-cache, and
results-cache components are all disabled — they belong to the scalable deployment modes.

`loki.loki.extraMemberlistConfig.abort_if_cluster_join_fails` is `false`. The subchart sets it
to `true`, which stops a Loki that is not Ready within about four minutes, and one replica has
no ring to join.

`loki.sidecar.rules.enabled` is `false`. That sidecar loads Loki alerting rules from labeled
ConfigMaps and Secrets, and needs read access to Secrets to do it.

### Tempo

Local trace storage at `/var/tempo/traces` with a WAL at `/var/tempo/wal`, 10Gi PVC, OTLP
receivers on `0.0.0.0:4317` (gRPC) and `0.0.0.0:4318` (HTTP).

### Promtail

Client URL templated to `http://{{ .Release.Name }}-loki:3100/loki/api/v1/push`. The
default scrape config handles the CRI log format and enriches with pod, namespace, and
container labels.

### kube-state-metrics and prometheus-node-exporter

Both carry `prometheus.io/scrape: "true"` pod annotations (ports 8080 and 9100
respectively) so the `role: pod` discovery in NIC's OTel collector finds them. This chart
deploys the exporters but no scraper, so without that collector nothing pulls them into
Mimir. The Kubernetes Views dashboards additionally need the collector's cAdvisor and
kubelet scrape jobs — see [Dashboards](/dashboards/#what-they-need-to-show-data).

`kube-state-metrics.collectors` is the subchart's default list without `secrets`, because
counting Secrets needs permission to read them all. The *Kubernetes Resource Count* panel in
two Kubernetes Views dashboards shows no Secrets count as a result.

## Common overrides

```yaml
# Production-ish install
grafana:
  admin:
    existingSecret: my-grafana-admin
  persistence:
    enabled: true
    size: 10Gi

loki:
  singleBinary:
    persistence:
      size: 100Gi

tempo:
  persistence:
    size: 50Gi

mimir:
  retention: 90d
  persistence:
    size: 200Gi
  resources:
    requests: { cpu: 500m, memory: 2Gi }

nebariapp:
  hostname: grafana.example.com
  keycloakHostname: keycloak.example.com
  landingPage:
    enabled: true
```

:::caution[Do not put secrets in values]
A Grafana admin password you choose and any object-store credentials should come from a
Kubernetes Secret, not from a values file committed to a GitOps repository. For Mimir's object store,
inject credentials with `global.extraEnvFrom` — see
[Mimir deployment modes](/mimir-modes/#using-a-cloud-bucket).
:::

## Inspecting the rendered output

```bash
helm template lgtm-pack chart --set nebariapp.enabled=false | less
helm get values lgtm-pack -n monitoring          # what you overrode
helm get values lgtm-pack -n monitoring --all    # everything, defaults included
```
