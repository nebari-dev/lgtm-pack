Contracts are documented in `docs/architecture/contracts.md`. Changing a contract updates that file in the same PR.

`helm dependency update chart && bash chart/tests/assert-rendering.sh` renders the chart and checks it, and `bash chart/tests/assert-package.sh` checks that the packaged chart renders the same. They need bash 3.2 or later, `helm`, mikefarah `yq` 4.53.2 or later and `jq`, and no cluster. Older `yq` mis-reads an array slice after a path (`.a[0:2]`), fixed in 4.53.2 by mikefarah/yq#2639. Where `sha256sum` is missing, as on macOS, the scripts use `shasum -a 256`.
