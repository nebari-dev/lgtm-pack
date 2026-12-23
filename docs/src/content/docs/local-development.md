---
title: Local development
description: Run the full LGTM stack on your laptop with k3d and Tilt.
---

## Prerequisites

- Docker
- [ctlptl](https://github.com/tilt-dev/ctlptl) — creates and deletes the k3d cluster
- [Tilt](https://docs.tilt.dev/install.html) — the dev loop
- [Helm](https://helm.sh) 3+
- [yq](https://github.com/mikefarah/yq) v4 (mikefarah), used by `chart/tests/assert-rendering.sh`

## Up and down

```bash
make up     # ctlptl apply + tilt up
make down   # tilt down + delete the k3d cluster
```

`make up` is idempotent: `ctlptl apply` creates the cluster only if it does not exist, and
the target detects an already-running Tilt rather than starting a second one.

| URL | What |
|---|---|
| `http://localhost:10350` | Tilt UI — per-resource logs and status |
| `http://localhost:3000` | Grafana (`admin` / `local-dev-only`) |

## What the dev stack changes

The Tiltfile installs the same chart with the overrides in `dev/values.yaml`:

```python
k8s_yaml(helm('chart', name='lgtm-pack', namespace='default',
              values=['dev/values.yaml']))
```

Development-only settings belong in that file, not in `chart/values.yaml`, which holds the
defaults every install gets. It sets a fixed Grafana password, because Tilt re-renders the
chart on every save and would otherwise generate a new one each time.

`nebariapp.enabled=false` because there is no nebari-operator on a bare k3d cluster, so
there is nothing to reconcile a `NebariApp`. Everything else — Grafana, Loki, Tempo,
monolithic Mimir, Promtail, kube-state-metrics, node-exporter — runs exactly as it would in
a cluster install.

Two guardrails worth knowing about:

- `allow_k8s_contexts('k3d-nebari-dev')` means Tilt refuses to deploy anywhere else. If you
  renamed the cluster in `ctlptl-config.yaml`, update this too or Tilt will stop you.
- `update_settings(k8s_upsert_timeout_secs=600)` raises the apply timeout, because the
  first run pulls a large set of upstream images.

The chart is deployed to the `default` namespace locally, not `monitoring`.

## The collector

Tilt also installs the OpenTelemetry collector that Nebari Infrastructure Core (NIC) runs,
as the DaemonSet `opentelemetry-collector-agent` in the `monitoring` namespace. It starts
with the pack's override ConfigMap, `opentelemetry-collector-overrides`, and sends to the
local Loki, Tempo and Mimir.

Its chart version and values come from two generated files in `dev/nic-collector/`:
`source.env` (the NIC commit and the collector chart version) and `values-local.yaml`
(NIC's values as rendered for its `local` provider). Do not edit them by hand. To move to
another NIC commit, run this with a NIC checkout that has it (needs `git` and `go`), then
review the diff:

```bash
NIC_DIR=../nebari-infrastructure-core scripts/regenerate-nic-collector-fixture.sh <nic-ref>
```

With the chart defaults, Promtail ships the container logs, and the override limits the
collector's logs pipeline to OTLP. To have the collector ship them instead, add this to
`dev/values.yaml`:

```yaml
promtail:
  enabled: false
```

The collector reads the override only when it starts. If the stack was already running,
restart it after Tilt has applied the change (and again after you change it back):

```bash
kubectl -n monitoring rollout restart daemonset/opentelemetry-collector-agent
```

Logs shipped by the collector carry other labels: query `{k8s_namespace_name="default"}`
in place of `{namespace="default"}`.

## Working on the chart

Tilt watches `chart/` and re-runs `helm template` on every save, so editing a template or a
value re-applies within seconds. Watch the affected resource in the Tilt UI for the rollout.

The Mimir StatefulSet carries a `checksum/config` annotation over its ConfigMap, so config
changes roll the pod automatically.

To render without deploying:

```bash
helm template lgtm-pack chart --set nebariapp.enabled=false | less
```

To check both Mimir modes render, and that the packaged chart renders the same as its folder:

```bash
bash chart/tests/assert-rendering.sh
bash chart/tests/assert-package.sh
```

The audit Loki's chart, `chart/audit-loki-chart`, is a copy of the shared Loki's with another
name. After changing the `loki` version in `chart/Chart.yaml`, make the copy again:

```bash
bash scripts/update-audit-loki-chart.sh
helm dependency update chart
```

## Verifying a change end to end

```bash
# Are logs flowing? Promtail should already be shipping container logs.
#   In Grafana: Explore -> Loki -> {namespace="default"}

# Is Mimir accepting writes?
kubectl exec -it sts/lgtm-pack-mimir -- wget -qO- localhost:8080/ready

# Are the dashboards provisioned?
kubectl get cm -l grafana_dashboard=1
```

For traces, send an OTLP payload to `lgtm-pack-tempo:4318` from a pod, or port-forward the
receiver and use [`telemetrygen`](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/cmd/telemetrygen):

```bash
kubectl port-forward svc/lgtm-pack-tempo 4317:4317
telemetrygen traces --otlp-insecure --otlp-endpoint localhost:4317 --traces 5
```

## Testing distributed Mimir locally

It fits on a laptop — the chart's `mimir-distributed` defaults are single replicas with
replication factor 1 — but it is a lot more pods and PVCs than monolithic mode. Add the
setting to `dev/values.yaml`, or install by hand:

```bash
helm install lgtm-pack chart -n default \
  --values dev/values.yaml \
  --set mimir-distributed.enabled=true
```

## Docs site

The docs you are reading build from `docs/`:

```bash
make docs              # dev server with hot reload at http://localhost:4321
make docs-build        # static build into docs/dist/
make docs-preview      # serve the production build
make docs-test         # unit tests
make docs-check-links  # build, then verify every internal link resolves
```

Pages live in `docs/src/content/docs/` — each `.md` or `.mdx` file becomes a page, and the
sidebar is configured in `docs/astro.config.mjs`. Merges to `main` publish to
[packs.nebari.dev/lgtm-pack/](https://packs.nebari.dev/lgtm-pack/); pull requests that
touch `docs/` get a preview URL posted as a comment.
