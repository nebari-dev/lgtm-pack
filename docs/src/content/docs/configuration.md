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
| `lokiAudit.*` | grafana-community/loki (the audit Loki, with `audit.enabled`) | 22.6.0, image pinned to the shared Loki's (3.7.11) | [values](https://github.com/grafana-community/helm-charts/tree/main/charts/loki) |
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
(`audit.lokiAccess.collector`), the gateway's proxy (`audit.lokiAccess.gateway`) and, with a
`keycloak` source, the Keycloak reader (`audit.lokiAccess.keycloakReader`). Its settings are under `lokiAudit.*`; Grafana gets no data source for it.

| Value | Default | Purpose |
|---|---|---|
| `audit.enabled` | `false` | Render the audit Loki and its NetworkPolicy, the audit dashboard and alert rules, with `audit.sources` the audit collector (a `v1` source) and the Keycloak reader (a `keycloak` source), and with `audit.route.hostname` the audit route. |
| `audit.lokiAccess.collector` | pods `app.kubernetes.io/name: audit-collector` of this release | NetworkPolicy peer that may write (port 3100). |
| `audit.lokiAccess.gateway` | Envoy Gateway's proxies in `envoy-gateway-system` | NetworkPolicy peer that may read (port 3100). |
| `audit.lokiAccess.keycloakReader` | pods `app.kubernetes.io/name: audit-keycloak-reader` of this release | NetworkPolicy peer that may write (port 3100), only with a `keycloak` source. |
| `audit.sources` | `[]` | Where audit events come from: `{namespace, app, format: v1, port}` for an application that sends them, `{namespace, app, format: keycloak, pod, container}` for Keycloak. Without a `v1` source the audit collector is not rendered, without a `keycloak` source the Keycloak reader is not. |
| `audit.collector.image` | `docker.io/otel/opentelemetry-collector-k8s:0.167.0` | The image of the audit collector and the Keycloak reader (`repository`, `tag`). |
| `audit.collector.resources` | requests 50m CPU and 64Mi, limit 256Mi | The audit collector's container resources. |
| `audit.collector.initContainers` | `wait-for-network-policy`, busybox `sleep 10` | Run before the collector listens, so its NetworkPolicy applies first. |
| `audit.collector.metricsScraper` | the pods of NIC's collector in `otelCollectorOverrides.namespace` | NetworkPolicy peer that may scrape the metrics port (8888) of the collector and the Keycloak reader. |
| `audit.keycloakReader.resources` | requests 50m CPU and 64Mi, limit 256Mi | The Keycloak reader's container resources. |
| `audit.keycloakReader.positionHostPath` | `/var/lib/nebari-audit-keycloak-reader` | Folder on each node where the reader keeps its place in Keycloak's logs. |
| `audit.keycloakReader.tolerations`, `nodeSelector`, `affinity` | empty | Where the reader runs: it must run on every node Keycloak can run on. |
| `audit.keycloakReader.dns` | the `k8s-app: kube-dns` pods in `kube-system` | NetworkPolicy peer the reader may look up names at (port 53). |
| `audit.route.hostname` | unset | The audit route's own hostname. Unset, no route renders. |
| `audit.route.issuer` | unset | The token issuer, as in the token's `iss`, for example `https://keycloak.example.com/realms/nebari`. Must be https, with no trailing slash. |
| `audit.route.allowInsecureIssuer` | `false` | Allow an `http://` issuer and JWKS address. Only for keys fetched over a network you trust, such as an in-cluster test Keycloak. |
| `audit.route.audience` | `audit` | The audience the token's `aud` must hold. Must be the audience Tapas asks for. |
| `audit.route.groups` | `[/auditors]` | The token's `groups` claim must hold one of these. Full group paths: see below. |
| `audit.route.timeout` | `30s` | The route answers 504 after this long (a Gateway API duration above zero). |
| `audit.route.jwksURI` | `""` (Keycloak's: `<issuer>/protocol/openid-connect/certs`) | Where Envoy fetches the issuer's signing keys. Must be https. |
| `audit.route.parentRef` | `nebari-gateway` in `envoy-gateway-system`, listener `https` | The Gateway listener the route attaches to. |

The audit Loki's pod first waits in the init container `wait-for-network-policy`, so its
NetworkPolicy applies before Loki listens. Its image is `docker.io/library/busybox:1.37.0`,
pulled by tag from Docker Hub; for a mirrored or air-gapped install, override
`lokiAudit.singleBinary.initContainers` and `audit.collector.initContainers` (each the whole
list, with the `image` of that entry pointing at your registry).

To turn it on:

1. Set `audit.enabled: true` and list the sources (below), then upgrade with
   `helm upgrade --reset-then-reuse-values` (or pass your values file): with
   `--reuse-values` the release's old values have none of `lokiAudit`'s defaults, and the
   render fails.
2. Restart Grafana, now and after each later change of `audit.sources` that adds or removes
   alert rules: it reads them only when it starts, and an upgrade does not restart it:
   `kubectl rollout restart deployment/<release>-grafana`. Without the restart the
   dashboard appears but no audit alert exists.
3. Confirm the rules loaded: in Grafana, **Alerting > Alert rules** lists the group
   `nebari-audit` in the Nebari folder (five rules with a `tapas` source listed, four with only other `v1` sources, three with none, and five more with a `keycloak` source), or
   `GET /api/v1/provisioning/alert-rules` as an admin lists the `nebari-audit-*` uids.
4. Give the alerts somewhere to go, and check that a test message reaches a person. Until you
   do, the alerts show only in Grafana and nobody is told that the audit log has stopped. See
   [Send the audit alerts to someone](#send-the-audit-alerts-to-someone).

### `audit.sources`: who may send audit events

An entry with `format: keycloak` is Keycloak, [below](#keycloak-as-a-source). Each `v1` entry gives one application its own port on the audit collector, a DaemonSet with the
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
13133, or a `format` is neither `v1` nor `keycloak`.

The collector drops an event that breaks one of the format's rules and still answers with
success. It logs one line per drop naming `debug/<app>.<rule>`, with no field value, and
counts it as `otelcol_exporter_sent_log_records{exporter="debug/<app>.<rule>"}` on port 8888
of its pod. Its pods are annotated `prometheus.io/scrape`, so NIC's collector scrapes that port
and sends the counts to Mimir; the collector's NetworkPolicy admits only
`audit.collector.metricsScraper` to it. If NIC's collector runs under another release name or
in another mode, set that value to match its pods. An attribute given twice breaks its field's rule, as a list does, and an empty
optional text field counts as absent. It does not batch or queue, so a sender gets the audit
Loki's own answer.

No event field value appears in the collector's log, with one exception: when the audit Loki
refuses an event (HTTP 400), the collector logs the refusal as Loki words it, which can name
the refused event's time and its `app`. Its log is not sampled, so every drop has its line.

`chart/tests/audit-collector.sh` runs the rendered config in the collector's image, in Docker,
against the format's test events, a stand-in for the audit Loki and the audit Loki's own image
and config.

### `audit.route`: who may read the audit Loki

The audit route is the only way to read the audit Loki from outside the cluster. It needs
Envoy Gateway (v1.9.1 is the version it was tested with): an HTTPRoute on its own hostname
forwards `GET /loki/api/v1/query_range`, and nothing else, to the audit Loki, behind a
SecurityPolicy that checks the caller's token. Tapas reads through it (its
`config.audit.read.url` is `https://<hostname>`).

```yaml
audit:
  enabled: true
  route:
    hostname: audit.example.com
    issuer: https://keycloak.example.com/realms/nebari
    # audience: audit           # the default; must match Tapas's
    # groups: [/auditors]       # full group paths
    # timeout: 30s
```

| Request | Answer |
|---|---|
| A token from the issuer, for the audience, whose `groups` holds one of `audit.route.groups` | the audit Loki's answer |
| No token, or one that fails verification (a changed signature, for example) | 401 |
| A valid token whose `groups` holds none of the groups | 403 |
| A valid token for another audience | 403 |
| Any other path or method | 404 |
| A query the audit Loki has not answered within `audit.route.timeout` | 504 |

**Groups are full paths.** The Keycloak groups mapper that fills the token's `groups` claim
must send full group paths (its `full.path` setting on), so the claim holds `/auditors`.
With bare names, Keycloak writes a subgroup such as `/team-x/auditors` as `auditors`, so a
subgroup named `auditors` anywhere in the realm would match, and whoever may create
subgroups could make themselves auditors. The default allows only `/auditors`, and a token
whose claim holds only the bare name `auditors` is answered 403. A deployment whose mapper
cannot send full paths sets `audit.route.groups` itself, and accepts that risk.

**The issuer and the signing keys use https.** Envoy fetches the signing keys from
`audit.route.jwksURI` (by default Keycloak's address under the issuer). Whoever can answer
that address can supply signing keys, and so any token, so the render refuses an `http://`
issuer or JWKS address unless `audit.route.allowInsecureIssuer: true` is set; set it only for
keys fetched over a network you trust, such as an in-cluster test Keycloak. Envoy checks the
JWKS server's certificate against its own system CA bundle only: when Keycloak's certificate
comes from a private CA the keys cannot be fetched and every call is answered 401. This chart
has no setting for a private CA yet.

The route renders only with `audit.enabled` and `audit.route.hostname`. Once
`audit.route.hostname` or `audit.route.issuer` is set, the render fails, with a message
naming the value, when:

- the hostname is empty or is not one lowercase DNS name (no scheme, port, path or wildcard);
- the issuer is empty, is not an https URL or ends with `/` (Keycloak's `iss` has none, so every
  token would be refused), or the JWKS address is not an https URL (http with
  `audit.route.allowInsecureIssuer`);
- the audience is empty or not a single name;
- `groups` is not a list of one or more names;
- the timeout is not a Gateway API duration above zero (Gateway API reads zero as no timeout);
- `parentRef` is empty.

Envoy Gateway would otherwise check no issuer, or no audience, and the route would let
through tokens it should not, or the route would be refused later, when it is applied. The audit Loki's NetworkPolicy must admit the gateway's proxies
(`audit.lokiAccess.gateway`), and the Gateway listener named in `audit.route.parentRef` must
admit routes from the release's namespace and serve the hostname.

Keep `audit.route.timeout` above the audit Loki's own query timeout
(`lokiAudit.loki.limits_config.query_timeout`, 25s), so that Loki answers a slow query
itself, and Tapas's time per query below it.

**When an auditor is told they are not an auditor.** Compare the two audience values first:
`audit.route.audience` here and the audience Tapas asks for (its `audit` entry in
`agentTokens.services` and `config.audit.read.service`). A token for another audience is
answered 403, the same answer as a token outside the group, so when the two differ every
auditor is told they are not one. Only then check the person's groups.

### Keycloak as a source

Restrict who can sign in to Grafana first
([lgtm-pack#41](https://github.com/nebari-dev/lgtm-pack/issues/41)): Keycloak's raw log lines,
with usernames, also reach the shared Loki, which Grafana's users can query.

```yaml
audit:
  enabled: true
  sources:
    - namespace: keycloak          # where Keycloak runs
      app: keycloak                # its name in the audit log
      format: keycloak             # Keycloak's event log lines; takes no port
      pod: keycloak-keycloakx-     # the start of its pod names (this is the default)
      container: keycloak          # its container (this is the default)
```

The Keycloak reader, the DaemonSet `<release>-audit-keycloak-reader`, reads that container's log
on each node and writes to the audit Loki. It stores sign-ins, failed sign-ins, sign-outs and
admin events: the time, the action, the result and error code, the person's Keycloak ID, the
client or the resource changed, and the IP address. It leaves out usernames, emails, session
and token IDs, and every other kind of event. Keycloak must log its successful events at info
level, in its default console format: a line of its event logger in another format is counted
as a reject.

The render fails when a `keycloak` entry has a `port`, two of them name one `namespace`, `pod` is
not the start of a pod name, `container` is not a DNS label,
`audit.keycloakReader.positionHostPath` is not an absolute path or has a `.`, `..` or empty part, a
trailing slash, a `:` or a `,`, or when `audit.lokiAccess.keycloakReader`,
`audit.collector.metricsScraper` or `audit.collector.initContainers` is empty (the last two also
with only a `keycloak` source).

After you add the source and upgrade, restart Grafana
(`kubectl rollout restart deployment/<release>-grafana`). Until then none of the five Keycloak
alerts below exists.

Before you list it:

- **Successful events:** Keycloak logs them at debug by default, so without this only failed
  sign-ins are stored. Set `KC_SPI_EVENTS_LISTENER__JBOSS_LOGGING__SUCCESS_LEVEL=info` in the
  environment of Keycloak's container. On a NIC cluster there is no option for it yet
  (nebari-dev/nebari-infrastructure-core#819).
- **Pod Security:** the reader runs as root and mounts the node's `/var/log/pods` read-only. The
  whole release namespace must be labelled `pod-security.kubernetes.io/enforce: privileged`. At
  `baseline` or `restricted` the reader gets no pods, and nothing else is affected.
- **Nodes:** give the reader the tolerations (and any node selector or affinity) of Keycloak's pods.
  With Keycloak on several nodes, no alert fires when one node's reader is down while another's
  works. Check with `kubectl get daemonset <release>-audit-keycloak-reader -n <release namespace>`
  that READY equals DESIRED, and with `kubectl get pods -A -o wide` that a reader runs on each of
  Keycloak's nodes: DESIRED leaves out a node whose taint the reader does not tolerate.
- **DNS:** if pods resolve names through something other than the `kube-dns` pods, such as
  NodeLocal DNSCache, set `audit.keycloakReader.dns`, or the reader cannot reach the audit Loki.
- **Keycloak's namespace:** whoever may create pods there can write audit events, from a pod with
  the same name prefix and container name.

The reader keeps its place over a restart, and retries with no time limit while the audit Loki is
down. Keycloak keeps no copy of its events, so one is lost when:

- the audit Loki refuses it for good (HTTP 400, for example);
- the audit Loki is down until the kubelet rotates the line away: by default after 10 to 20 MiB
  more of Keycloak's log. From about 40 log lines a second that is before the alert fires; raise
  the kubelet's `containerLogMaxSize` on Keycloak's nodes;
- a Keycloak pod is removed before the reader has read its log, since its log folder goes with
  it: avoid a Keycloak rollout while the audit Loki is down;
- Keycloak runs on several nodes and one node's reader falls more than 24 hours behind another's:
  the audit Loki refuses that backlog;
- one node's backlog is in several files (the current log and a rotated one, or that of a previous
  container) with lines more than 24 hours apart: the reader reads them at the same time, and the
  audit Loki can refuse the older ones. So the alert "Keycloak audit events were dropped" can fire
  once when you first list the source, for events from before that.

`chart/tests/audit-keycloak.sh` runs the rendered reader in Docker on Keycloak's log lines, through
a restart, an outage and refusals.

### The audit dashboard and alerts

With `audit.enabled`, Grafana gets the dashboard **Nebari Audit Export** and the audit
alert rules, both in the Nebari folder. They read Mimir only: the metrics Tapas sends through NIC's
collector (`tapas_audit_*`) and the audit collector's and the Keycloak reader's own counts. Grafana gets
no data source for the audit Loki. The dashboard does not show the Keycloak reader's counts yet.

| Alert | Fires when | What to do |
|---|---|---|
| Audit events are not being sent | the oldest event waiting in Tapas has waited over 3 minutes, for 5 minutes (within 10 minutes of it being written) | check the audit collector and the audit Loki, then run `javo audit set-aside list` in the Tapas pod |
| Audit events are set aside | Tapas has set aside any event the audit log refused | run `javo audit set-aside list`, then retry or discard |
| Audit events were rejected | the audit collector dropped an event that breaks a rule of the format, in the last 5 minutes | read the collector's log line for the rule (`kubectl logs`, the command is in the alert), then fix the sender |
| Tapas audit export metrics are missing (with a `tapas` source listed) | Mimir has had no `tapas_audit_export_oldest_age` sample for 5 minutes, for 1 minute | check that Tapas runs, that its audit export is on, and that its `OTEL_*` settings send metrics to NIC's collector |
| Audit collector metrics are missing (with a `v1` source listed) | Mimir has had none of the audit collector's own series for 5 minutes, for 1 minute | check that the audit collector runs, and that NIC's collector pods match `audit.collector.metricsScraper` and scrape annotated pods |

With a `keycloak` source, five more:

| Alert | Fires when | What to do |
|---|---|---|
| Keycloak audit events were rejected | the Keycloak reader could not read an event line, or the event breaks a rule of the format, in the last 5 minutes | for rule `keycloak.unparsed`, check Keycloak's console log format and version; otherwise read the reader's log line for the rule |
| Keycloak audit events were dropped | the audit Loki refused an event for good, in the last 5 minutes | read the status in the reader's log, then check the audit Loki |
| The Keycloak reader is not getting events into the audit Loki | sends have not gone through for 5 minutes, for 1 minute | check that the audit Loki runs and that `audit.keycloakReader.dns` matches the cluster's DNS, before Keycloak's log rotates |
| The Keycloak reader finds no Keycloak log | no reader has had a Keycloak log file open for 10 minutes, for 1 minute | check that Keycloak runs, that `namespace`, `pod` and `container` name it, that a reader runs on its node, and that the node (SELinux, for example) lets it read the files |
| Keycloak reader metrics are missing | Mimir has had none of the reader's own series for 5 minutes, for 1 minute | check that the reader's pods run (the namespace must admit `privileged` pods), and `audit.collector.metricsScraper` as above |

"Finds no Keycloak log" takes all readers and `keycloak` sources together, so it does not catch
one bad node among several, or one of two sources.

The first three of the first table read no data as nothing to report: a quiet export, or nothing rejected since
the collector started. After a gap in the collector's metrics (Mimir or the scrape was down) the
rejects rule does not alert again on old rejects, but it also misses rejects from during the
gap, unless the collector started in the last 10 minutes: after an outage, check the
collector's log. The Keycloak reader's rejected and dropped rules work the same way, by the
reader's metrics and log. The first table's two absence rules cover the paths themselves, so a Tapas that
stopped reporting or a collector nobody scrapes is an alert, within 7 minutes of the last
sample. The Tapas one renders only with a source whose `app` is `tapas`, and the collector
one with any `v1` source: without a source nothing sends, and a deployment that does not list
Tapas would otherwise get the Tapas alert forever. The audit
collector's own series carry the job `<namespace>/nebari-audit-collector`: its `service.name`, after
the pod's namespace, which NIC's collector adds. The rules and the dashboard match it with or
without the namespace. The absence rule sees the collector as a whole: one of
several collector pods that stops is not caught while the others report. The rules use the
names Mimir gives these metrics with its default OTLP settings (no unit or `_total` suffix);
a Mimir set to add suffixes would leave them with no data, and the absence rules would fire.

Grafana reads alert rule files when it starts. An init container copies them in before Grafana
starts, without signing in, so they still load after an admin changes the password in the UI.
After you turn `audit.enabled` on, change `audit.sources` so that rules come or go (a `keycloak`
source, one with app `tapas`, the first or last `v1` source), or upgrade to a chart with changed rules, restart Grafana
(`kubectl rollout restart deployment/<release>-grafana`) to load them. The dashboard needs no
restart. Turning `audit.enabled` off, or removing a source, takes the rules out of the files, but
rules Grafana has already loaded stay in its database, also after a restart, and as provisioned
rules neither the UI nor the API deletes them. After the last `keycloak` or `v1` source is removed,
its "metrics are missing" alert fires until the rule is deleted; the `tapas` one fires once Tapas
stops sending its metrics. To remove them, add a ConfigMap labelled `grafana_alert: "1"` in Grafana's namespace whose
file lists them under `deleteRules`, restart Grafana, then delete that ConfigMap:

```yaml
apiVersion: 1
deleteRules:
  - {orgId: 1, uid: nebari-audit-oldest-waiting}
  - {orgId: 1, uid: nebari-audit-set-aside}
  - {orgId: 1, uid: nebari-audit-rejects}
  - {orgId: 1, uid: nebari-audit-tapas-metrics-missing}
  - {orgId: 1, uid: nebari-audit-collector-metrics-missing}
  - {orgId: 1, uid: nebari-audit-keycloak-rejects}
  - {orgId: 1, uid: nebari-audit-keycloak-dropped}
  - {orgId: 1, uid: nebari-audit-keycloak-stuck}
  - {orgId: 1, uid: nebari-audit-keycloak-no-log}
  - {orgId: 1, uid: nebari-audit-keycloak-metrics-missing}
```

This is the list for `audit.enabled` off. For a removed source, list only its rules: the five
`nebari-audit-keycloak-*` for the last `keycloak` source, `nebari-audit-tapas-metrics-missing` for
`tapas`, and `nebari-audit-collector-metrics-missing` for the last `v1` source.

### Send the audit alerts to someone

An audit log can stop without anything else breaking: people keep working, and the gap shows
only when somebody needs the events. The audit alerts are there to catch that, but Grafana has
nowhere to send them by default. Its default contact point is empty, so an alert fires, shows
in Grafana, and nobody hears about it. Set a destination as part of turning audit on.

Every audit alert has the label `component: audit`, so you can send them to one place and leave
other alerts as they are.

There are two ways to do it:

- **With persistent storage for Grafana:** turn storage on, then set the destination in the UI.
  This suits most installs.
- **Without storage:** set it [in a file](#set-it-in-a-file-instead). Do not use the UI: this
  chart runs Grafana without storage by default, and then contact points and policies set in the
  UI are lost whenever Grafana gets a new pod: on an upgrade, when its node is replaced, or after
  `kubectl rollout restart`. The alert rules come back, the destination does not, and nothing
  warns you.

#### Turn on storage for Grafana

Do this before you set anything in the UI:

```yaml
grafana:
  persistence:
    enabled: true
    size: 1Gi
  deploymentStrategy:
    type: RollingUpdate
    rollingUpdate:
      maxSurge: 0
      maxUnavailable: 1
```

`maxSurge: 0` stops the old pod before starting the new one, so Grafana is down for a short time
on each restart. A `ReadWriteOnce` volume can be mounted on one node only, so with the default
rolling update a new pod on another node would wait forever. `type: Recreate` does the same on a
new install, but Kubernetes refuses it on an existing one that Argo CD deploys with server-side
apply. Turning storage on starts Grafana with a new database, so anything already set in the UI
is lost this once.

After the upgrade, check that the claim is `Bound` before you go on:

```bash
kubectl -n monitoring get pvc <release>-grafana
```

#### Set it in the UI

Only with storage on, as above. You need the Grafana `Admin` role.

1. Set up what the contact point needs: see [Amazon SNS](#amazon-sns) or [Email](#email).
   Grafana has contact points for Slack, PagerDuty and others too.
2. Go to **Alerting > Notification configuration > Contact points** and select
   **New contact point**. Name it `audit-alerts`, pick the integration and fill in its settings.
3. Select **Test**, then **Send test notification**. Check that the message arrived where a
   person will read it: Grafana only knows that the service accepted it. Then select
   **Save contact point**.
4. On the **Notification policies** tab, select **Add route** on the default policy. Set the
   label to `component`, the operator to `=`, the value to `audit`, and the contact point to
   `audit-alerts`, then select **Add route**. Without this step the contact point stays unused.

Repeat the test after an upgrade, and when the people who get the alerts change.

#### Amazon SNS

On AWS, Grafana can publish to an SNS topic with its pod's IAM role, so there is no password to
store and no mail server to run. SNS then emails everyone subscribed to the topic.

1. Create the topic and subscribe each person:

   ```bash
   aws sns create-topic --name nebari-audit-alerts
   aws sns subscribe --topic-arn <topic ARN> --protocol email \
     --notification-endpoint person@example.com
   ```

   AWS sends each person a confirmation email. Nothing reaches them until they select its link.
2. Create an IAM role that may publish to this topic only. For EKS Pod Identity, its trust
   policy and permissions are:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [{
       "Effect": "Allow",
       "Principal": {"Service": "pods.eks.amazonaws.com"},
       "Action": ["sts:AssumeRole", "sts:TagSession"]
     }]
   }
   ```

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [{
       "Effect": "Allow",
       "Action": "sns:Publish",
       "Resource": "<topic ARN>"
     }]
   }
   ```

3. Give the role to Grafana's ServiceAccount, `<release>-grafana`, then restart Grafana. A pod
   gets its Pod Identity credentials only when it is created.

   ```bash
   aws eks create-pod-identity-association --cluster-name <cluster> \
     --namespace monitoring --service-account <release>-grafana --role-arn <role ARN>
   kubectl -n monitoring rollout restart deployment/<release>-grafana
   ```

   The cluster needs the EKS Pod Identity Agent add-on. With IRSA instead, set
   `grafana.serviceAccount.annotations` to the role.
4. In the contact point, choose **AWS SNS**, set **SNS topic ARN**, and under
   **SigV4 Authentication** select **Add** and set **Region**. Leave the access key and secret
   key empty, so that Grafana uses the pod's role.

If the test fails with an access error, check that the association names the right ServiceAccount
and that Grafana's pod is newer than the association. If it succeeds but no email arrives, check
that the subscription is confirmed.

#### Email

Grafana sends email through an SMTP server that you provide. Amazon SES works too, with an SMTP
username and password: Grafana cannot send through SES with an IAM role. Put the login in a
Secret with the keys `user` and `password`, and set the server:

```yaml
grafana:
  smtp:
    existingSecret: grafana-smtp
  grafana.ini:
    smtp:
      enabled: true
      host: smtp.example.com:587
      from_address: grafana@example.com
```

In the contact point, choose **Email** and set **Addresses**. Without the SMTP settings, an email
contact point can still be saved, but Grafana only logs `SMTP not configured` for each alert.

#### Set it in a file instead

If you deploy from Git, or run Grafana without storage, put the destination in a ConfigMap in
Grafana's namespace. Grafana loads it the same way as the audit alert rules, each time it starts,
so it survives a new pod. The UI then shows it but cannot change it.

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: audit-alert-destination
  namespace: monitoring
  labels:
    grafana_alert: "1"
data:
  audit-alert-destination.yaml: |
    apiVersion: 1
    contactPoints:
      - orgId: 1
        name: audit-alerts
        receivers:
          - uid: audit-alerts
            type: sns
            settings:
              topic_arn: <topic ARN>
              sigv4:
                region: <region>
    policies:
      - orgId: 1
        receiver: audit-alerts
        group_by: [grafana_folder, alertname]
```

For email, use `type: email` and `settings: {addresses: person@example.com}`. Restart Grafana to
load it, then send a test from the contact point in the UI. Two things to know first:

- `policies` replaces the whole notification policy tree, including policies set in the UI. The
  one above sends every Grafana alert to this contact point, not only the audit ones.
- Grafana does not start if the file has a mistake, such as a policy naming a contact point that
  does not exist. Try a change on a test cluster first.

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
| `nebariapp.auth.allowedGroups` | `[]` | Keycloak groups that may sign in to Grafana, as Viewer; `admin` always may, and everyone else is refused. Empty lets every realm user in. Existing sessions survive, `viewer` must be listed to be allowed, and a `grafana.env` override of `GF_AUTH_GENERIC_OAUTH_ROLE_ATTRIBUTE_PATH` must be removed: read [Restricting who can sign in](/nebari-integration/#restricting-who-can-sign-in) first. |
| `nebariapp.auth.*` | see below | Keycloak client and Grafana OAuth. |
| `nebariapp.landingPage.*` | disabled | Nebari landing-page tile. |
| `nebariapp.additionalServices` | unset | Expose Loki/Tempo/Mimir push endpoints through the same host. |

Auth defaults: `enabled: true`, `provider: keycloak`, `provisionClient: true`,
`enforceAtGateway: false`, `redirectURI: /login/generic_oauth`, scopes
`openid profile email groups`, groups `admin` and `viewer`, `allowedGroups: []`.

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
| `grafana.sidecar.alerts.enabled`, `initAlerts` | `true`, `true` | Loads alert rule ConfigMaps (label `grafana_alert`) once, before Grafana starts, without the admin password. A rule change takes effect when Grafana restarts. |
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
