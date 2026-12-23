---
title: Deploying on Nebari
description: GitOps deployment of the Nebari LGTM Pack on a Nebari cluster.
---

On a GitOps-managed Nebari cluster, deploy the pack as an Argo CD `Application` in the
`nebari-apps` project. The `Application` sources the chart from the Nebari Helm repository.
Two ready-to-edit manifests live in
[`examples/argocd-application.yaml`](https://github.com/nebari-dev/lgtm-pack/blob/main/examples/argocd-application.yaml)
— one per [Mimir deployment mode](/mimir-modes/).

:::caution[The example file holds two alternatives]
Both documents describe the *same* release. Committing or applying the file as-is would
deploy only the last one. Copy the one you want into its own file first.
:::

## The manifest

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: lgtm-pack
  namespace: argocd
  labels:
    app.kubernetes.io/part-of: nebari-packs
    app.kubernetes.io/managed-by: nebari-infrastructure-core
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: nebari-apps

  source:
    chart: nebari-lgtm-pack
    repoURL: https://raw.githubusercontent.com/nebari-dev/helm-repository/gh-pages/
    targetRevision: 0.4.2
    helm:
      releaseName: lgtm-pack
      values: |
        nebariapp:
          hostname: grafana.example.com
          keycloakHostname: keycloak.example.com

  destination:
    server: https://kubernetes.default.svc
    namespace: monitoring

  # The chart generates Grafana's admin password, and Argo CD renders a new one
  # each time. Keep the one already in the cluster.
  ignoreDifferences:
    - kind: Secret
      name: lgtm-pack-grafana-admin
      jsonPointers:
        - /data/admin-password

  syncPolicy:
    managedNamespaceMetadata:
      labels:
        nebari.dev/managed: "true"
    automated:
      prune: true
      selfHeal: true
      allowEmpty: false
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
      # Makes syncs honor ignoreDifferences above, not just the diff view.
      - RespectIgnoreDifferences=true
    retry:
      limit: 5
      backoff: { duration: 5s, factor: 2, maxDuration: 3m }
```

Set `nebariapp.hostname` and `nebariapp.keycloakHostname` to your cluster's values, then
add the `Application` in one of two ways:

- **Through your own GitOps path (recommended).** Commit the manifest to a directory you
  own, synced by your own app-of-apps, for example a `packs/` directory in a repository
  of yours. Later changes, such as an upgrade, are then a commit.
- **As a one-off:** `kubectl apply -n argocd -f lgtm-pack.yaml`. Later changes are then
  edits to the live `Application`.

Do not put it in the `apps/` folder of the GitOps repository NIC bootstraps. That folder
belongs to NIC: its root Application syncs it in the `foundational` project, and
`nic deploy --regen-apps` rewrites it. See NIC's
[Argo CD project scoping](https://github.com/nebari-dev/nebari-infrastructure-core/blob/main/docs/operations/argocd-project-scoping.md)
for the rule.

On a cluster that NIC does not manage, set `project` to an Argo CD project there that
allows the chart repository, the `monitoring` namespace and the chart's cluster-scoped
resources.

## What each part is doing

**`project: nebari-apps`** is the Argo CD project NIC creates for software packs. NIC locks
Argo CD's `default` project to deny-all, so an `Application` left in `default` never syncs.

**`targetRevision`** pins a published chart version. Leave it pinned; `*` would let a chart
release roll the whole observability stack unannounced.

**`managedNamespaceMetadata`** applies `nebari.dev/managed: "true"` to the destination
namespace. The nebari-operator only reconciles `NebariApp` resources in labeled namespaces,
so without this the `NebariApp` is created and then ignored — Grafana never gets a route.

**`CreateNamespace=true`** is what makes `managedNamespaceMetadata` take effect; together
they are how the namespace gets created *and* opted in without a separate manifest.

:::caution[`managedNamespaceMetadata` only labels a namespace its own Application creates]
If `monitoring` already exists, this Application will not add the label to it. On a NIC
cluster that is normally fine — NIC's own `opentelemetry-collector` Application (sync-wave
4) creates `monitoring` and applies `nebari.dev/managed: "true"` for exactly this reason,
so the label is already there and the block above is belt-and-braces. But if you deploy
into some *other* pre-existing namespace, label it yourself:

```bash
kubectl label namespace <ns> nebari.dev/managed=true
```
:::

**`ServerSideApply=true`** matters because the Grafana subchart renders large dashboard
ConfigMaps. Client-side apply stores the full resource in the
`last-applied-configuration` annotation and can exceed the 256KB annotation limit.

**`ignoreDifferences` and `RespectIgnoreDifferences=true`** keep the generated Grafana
password stable. Argo CD renders the chart without cluster access, so each render contains
a new random password. Without these settings a sync can replace the Secret. The password
stays random, but a running Grafana keeps the old one until its pod restarts, and Grafana
with persistent storage keeps it for good. If you set `grafana.admin.existingSecret`, you
do not need them. Change the Secret name if your release is not called `lgtm-pack`.

**`prune: true` and `selfHeal: true`** mean Argo CD removes resources you delete from the
chart and reverts manual `kubectl edit`s. Expect drift to be undone.

## Distributed Mimir

Same manifest, one extra values block:

```yaml
      values: |
        nebariapp:
          hostname: grafana.example.com
          keycloakHostname: keycloak.example.com
        mimir-distributed:
          enabled: true
```

Enabling it suppresses the monolithic StatefulSet and re-points the Grafana datasource and
the OTel collector override at the gateway automatically. The bundled MinIO ships
development-grade defaults — read [Mimir deployment modes](/mimir-modes/) before running
this in production.

## Sync ordering

The chart's post-install hook rolls NIC's OTel collector DaemonSet, and it tolerates
arriving before NIC has reconciled the collector: the Job waits up to five minutes for the
DaemonSet to exist before failing. So there is no ordering constraint between this
Application and NIC's own — install in either order.

## Verifying the sync

```bash
kubectl -n argocd get application lgtm-pack
argocd app get lgtm-pack

# The namespace label the operator depends on
kubectl get namespace monitoring -o jsonpath='{.metadata.labels}'

# The route the operator produced
kubectl -n monitoring get nebariapp,httproute
```

## Upgrading

Moving to 0.3.x from an earlier release? Read
[Upgrading from 0.2.2 or earlier](#upgrading-from-022-or-earlier) and
[Upgrading from 0.3.0 or earlier](#upgrading-from-030-or-earlier) below before you bump
`targetRevision`. If your `Application` still says `project: default`, change it to
`project: nebari-apps` in the same change. If you keep the manifest in NIC's `apps/` folder,
move it to a path of your own (see [The manifest](#the-manifest)), because
`nic deploy --regen-apps` rewrites that folder. Do not just delete it there: NIC's root
Application would prune the `Application`, and its finalizer deletes the whole stack. Add
the annotation `argocd.argoproj.io/sync-options: Prune=false` first, let the root
Application sync, then move the file and keep the annotation in the new copy. If you added
it with `kubectl apply`, edit
the live `Application` (`kubectl -n argocd edit application lgtm-pack`) instead of
committing.

Bump `targetRevision` and commit. With `automated` sync on, Argo CD applies it; otherwise
sync manually. Helm hooks run on upgrade too, so the collector DaemonSet is rolled again
and picks up any endpoint change — which is what makes switching Mimir modes a one-line
values edit. If you changed the Grafana admin password in the UI, also restart the Grafana
pod after a switch.

Note that switching modes does not migrate metrics data between the PVC and the object
store. See [Mimir deployment modes](/mimir-modes/).

### Upgrading from 0.2.2 or earlier

Those versions gave Grafana the password `admin`. The upgrade replaces it with a generated
one, including in a persistent Grafana database. A password you already changed in the UI is
left alone. Kubernetes 1.29 or newer is required.

- Add `ignoreDifferences` and `RespectIgnoreDifferences=true` from the manifest above.
- Remove `grafana.adminPassword: admin` if you set it. The chart refuses to render with it.
- If Grafana uses persistent storage and you never changed the password, check that its log
  says `admin-password hook: replaced the default password`. Grafana does not say when a
  login is blocked by too many failed attempts, so the hook can miss `admin` if both the
  admin's username and email are blocked. If the line is missing, wait five minutes and
  restart the Grafana pod.
- If Grafana was reachable by people you do not trust and uses persistent storage, check it
  for users, service accounts and API keys you do not recognize. Changing the password does
  not remove them.

### Upgrading from 0.3.0 or earlier

Grafana, Loki and kube-state-metrics can no longer read Secrets, and Promtail can no longer
run commands in other pods. Before you upgrade, check that nothing depends on it. This should
return nothing:

```bash
for label in grafana_dashboard grafana_datasource grafana_alert grafana_notifier grafana_plugin loki_rule; do
  kubectl get secrets -A -l "$label"
done
```

Move anything they list to a ConfigMap. For datasources with a password, see
[Datasources that need a password](/dashboards/#datasources-that-need-a-password).

If you load Loki alerting rules from ConfigMaps labeled `loki_rule`, set
`loki.sidecar.rules.enabled: true`, `loki.sidecar.rules.resource: configmap` and
`loki.rbac.namespaced: true`. Loki can then read Secrets in its own namespace only.

If you upgrade with Helm, do not use `--reuse-values`. It keeps the old chart's defaults,
including the access to Secrets, so the chart refuses to render. Pass your values file, or
use `--reset-then-reuse-values`. Afterwards, every answer here should be `no`. Replace
`lgtm-pack` and `monitoring` with your release and namespace, because `kubectl` also says
`no` for an account that does not exist:

```bash
for account in lgtm-pack-grafana lgtm-pack-loki lgtm-pack-kube-state-metrics lgtm-pack-promtail; do
  kubectl auth can-i list secrets -A --as "system:serviceaccount:monitoring:$account"
  kubectl auth can-i get nodes --subresource=proxy --as "system:serviceaccount:monitoring:$account"
done
```

If you already set `grafana.rbac.create: false` or `promtail.rbac.create: false` and manage
that RBAC yourself, also set `rbac.grafana.create: false` or `rbac.promtail.create: false`.
Otherwise this chart adds its own role, including any `grafana.rbac.extraClusterRoleRules`.

If you use `grafana.rbac.useExistingRole` or `grafana.rbac.useExistingClusterRole`, set
`grafana.rbac.create: true`. Otherwise this chart's role replaces yours.

### Upgrading from 0.3.2 or earlier

This release moves Grafana to Grafana 13, Tempo to Tempo 3 and Loki to Loki 3.7, and takes the
Grafana, Loki and Tempo subcharts from the `grafana-community` repository, where they are
maintained now. Replace `lgtm-pack` and `monitoring` below with your release and namespace.

Before you upgrade:

- Flush Tempo. Tempo 3 does not read the write-ahead log Tempo 2.9 leaves behind, so traces
  Tempo has not yet written to storage are lost. Tempo writes them when asked:

  ```bash
  kubectl -n monitoring port-forward statefulset/lgtm-pack-tempo 3200 &
  curl -X POST http://localhost:3200/flush
  ```

  Wait a minute, then upgrade. Traces sent between the flush and the upgrade are not kept.
  There is no way back from Tempo 3 to Tempo 2.
- Back up Grafana's database if Grafana uses persistent storage
  (`grafana.persistence.enabled`). Grafana 13 moves dashboards and folders to a new storage
  on first start, and Grafana 12 cannot read the result. Without persistent storage there is
  nothing to keep.

When you upgrade with Helm, do not use `--reuse-values`. It keeps the old chart's image pins,
so Grafana stays on 12.4.17 and the monolithic Mimir on 3.0.1. Pass your values file, or use
`--reset-then-reuse-values`.

Things that change on their own:

- The Loki StatefulSet now keeps its volume when the StatefulSet is deleted or scaled down.
  To delete it with the StatefulSet as before, set
  `loki.singleBinary.persistence.enableStatefulSetAutoDeletePVC: true`.
- In Loki 3.7, a label parsed from a log line no longer replaces structured metadata of the
  same name, so some queries can return different results.
- Some objects are renamed, which matters only to tooling that names them: `loki-canary`,
  `loki-headless` and `loki-runtime` now start with the release name.
- Tempo no longer listens for OpenCensus: Tempo 3 removed that receiver, and the Tempo
  Service and pod no longer have port 55678. A sender still using it gets connection
  refused; send OTLP to port 4317 or 4318 instead.
- prometheus-node-exporter now skips some filesystems by default, so the node dashboards'
  filesystem series can change. Its arguments are
  `--collector.filesystem.mount-points-exclude=^/(dev|proc|sys|run/containerd/.+|var/lib/docker/.+|var/lib/kubelet/.+)($|/)`
  and
  `--collector.filesystem.fs-types-exclude=^(autofs|binfmt_misc|bpf|cgroup2?|configfs|debugfs|devpts|devtmpfs|fusectl|hugetlbfs|iso9660|mqueue|nsfs|overlay|proc|procfs|pstore|rpc_pipefs|securityfs|selinuxfs|squashfs|sysfs|tracefs|erofs)$`.
  To change them, set `prometheus-node-exporter.defaultArgs`.
- With `mimir-distributed.enabled`, the Mimir subchart now asks for Kubernetes 1.32 or newer.
  Helm still installs it on older versions, but Grafana Labs does not test it there.

Afterwards, check that every pod is Ready and that Tempo still answers for a trace you sent
before the upgrade:

```bash
kubectl -n monitoring get pods
kubectl -n monitoring port-forward statefulset/lgtm-pack-tempo 3200 &
curl http://localhost:3200/api/v2/traces/<trace-id>
```
