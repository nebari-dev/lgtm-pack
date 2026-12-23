#!/usr/bin/env bash
# Rebuild chart/audit-loki-chart from the shared Loki's chart. Run it after
# changing the version of the `loki` dependency in chart/Chart.yaml.
#
# The audit Loki is the shared Loki's chart under another name. Helm writes each
# dependency of a packaged chart to charts/<chart name>/, whatever its alias, so
# two charts named loki end up in one folder and Helm reads them back as one.
# The copy's only change is its name.
#
# Prerequisites: helm, network access to the chart's repository.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COPY="$ROOT/chart/audit-loki-chart"

# loki_field <key>: a field of the `loki` dependency in Chart.yaml.
loki_field() {
  awk -v key="$1:" '$1 == "-" && $2 == "name:" { on = ($3 == "loki") } on && $1 == key { print $2; exit }' "$ROOT/chart/Chart.yaml"
}
version="$(loki_field version)"
repository="$(loki_field repository)"
[ -n "$version" ] && [ -n "$repository" ] || { echo "no loki dependency in chart/Chart.yaml" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
helm pull loki --repo "$repository" --version "$version" --untar --untardir "$work"
grep -q '^name: loki$' "$work/loki/Chart.yaml" || { echo "loki ${version}: no line 'name: loki' in its Chart.yaml" >&2; exit 1; }
sed 's/^name: loki$/name: lokiAudit/' "$work/loki/Chart.yaml" > "$work/Chart.yaml"
mv "$work/Chart.yaml" "$work/loki/Chart.yaml"
rm -rf "$COPY"
mv "$work/loki" "$COPY"

awk -v v="$version" '
  $1 == "-" && $2 == "name:" { on = ($3 == "lokiAudit") }
  on && $1 == "version:" { sub(/version:.*/, "version: " v) }
  { print }' "$ROOT/chart/Chart.yaml" > "$work/Chart.yaml"
cat "$work/Chart.yaml" > "$ROOT/chart/Chart.yaml"

echo "chart/audit-loki-chart is Loki chart ${version}. Now run: helm dependency update chart"
