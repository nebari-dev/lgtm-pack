# Notes for coding agents

## Contracts and patterns

Contracts are documented in `docs/architecture/contracts.md`, and the patterns the chart follows in `docs/architecture/patterns.md`. Changing a contract or a pattern updates that file in the same PR.

## Tests

`helm dependency update chart && bash chart/tests/assert-rendering.sh` renders the chart and checks it. It needs `helm`, mikefarah `yq` v4 and `jq`, and no cluster.
