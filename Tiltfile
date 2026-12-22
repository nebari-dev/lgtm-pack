# -*- mode: Python -*-
# Tiltfile for nebari-lgtm-pack local development
#
# No custom images to build — all upstream Grafana images used as-is.
# References:
# - Tilt helm integration: https://docs.tilt.dev/helm.html
# - allow_k8s_contexts: https://docs.tilt.dev/api.html#api.allow_k8s_contexts

# Increase apply timeout for slow operations like image pulls
# Reference: https://docs.tilt.dev/api.html#api.update_settings
update_settings(k8s_upsert_timeout_secs=600)

# Safety: Only allow deployment to local k3d cluster
allow_k8s_contexts('k3d-nebari-dev')

# Deploy the Helm chart
# Reference: https://docs.tilt.dev/helm.html
k8s_yaml(helm(
    'chart',
    name='lgtm-pack',
    namespace='default',
    values=['dev/values.yaml'],
))

# NIC's OpenTelemetry collector, as a NIC cluster runs it: the chart version in
# dev/nic-collector/source.env with the values beside it. Both files are written
# by scripts/regenerate-nic-collector-fixture.sh.
def collector_chart_version():
    path = 'dev/nic-collector/source.env'
    # read_file also makes Tilt reload when the file changes.
    for line in str(read_file(path)).splitlines():
        key, _, value = line.partition('=')
        if key == 'COLLECTOR_CHART_VERSION' and value.strip():
            return value.strip()
    fail('%s sets no COLLECTOR_CHART_VERSION: ' % path +
         'run scripts/regenerate-nic-collector-fixture.sh <nic-ref>')

collector_values = 'dev/nic-collector/values-local.yaml'
# local() does not watch the files its command reads.
watch_file(collector_values)

k8s_yaml(blob('''
apiVersion: v1
kind: Namespace
metadata:
  name: monitoring
'''))
k8s_yaml(local([
    'helm', 'template', 'opentelemetry-collector', 'opentelemetry-collector',
    '--repo', 'https://open-telemetry.github.io/opentelemetry-helm-charts',
    '--version', collector_chart_version(),
    '--namespace', 'monitoring',
    '--values', collector_values,
], quiet=True))

# The collector mounts the pack's override ConfigMap. Tilt applies ConfigMaps
# and Namespaces before any workload, so it is there when the collector starts.
k8s_resource(
    workload='opentelemetry-collector-agent',
    labels=['collector'],
)

# The pack's post-install Job restarts the collector. Helm runs it after the
# install; Tilt applies it like any Job, so hold it until the collector is
# ready. A restart during the first pod's start fails that pod and `tilt ci`.
k8s_resource(
    workload='lgtm-pack-nebari-lgtm-pack-otel-rollout',
    resource_deps=['opentelemetry-collector-agent'],
    labels=['collector'],
)

# Configure Grafana resource for port forwarding
# Reference: https://docs.tilt.dev/api.html#api.k8s_resource
k8s_resource(
    workload='lgtm-pack-grafana',
    port_forwards=['3000:3000'],
    labels=['grafana'],
)

# Label observability backend resources
k8s_resource(
    workload='lgtm-pack-loki',
    labels=['loki'],
)

k8s_resource(
    workload='lgtm-pack-tempo',
    labels=['tempo'],
)

k8s_resource(
    workload='lgtm-pack-mimir',
    labels=['mimir'],
)
