# sjcad-occt-wasm

Public open-source distribution repository for patched `occt-wasm` WebAssembly builds (Open CASCADE Technology `V8.0.2` under `LGPL-2.1-only WITH OCCT-exception-1.0`, `occt-wasm` facade under `MIT OR Apache-2.0`).

This repository contains **only** open-source upstream manifests, text patches, reproducible build scripts, third-party license notices, and immutable GitHub Release tarballs (`occt-wasm-sjcad-<version>.tgz` + `SHA256SUMS`).

## Reproducing a Build Locally
```bash
chmod +x wasm/scripts/build-local.sh
./wasm/scripts/build-local.sh
```

See `THIRD_PARTY_NOTICES.md` and `wasm/upstream.json` for exact pinned upstream commits, patches, and LGPL-2.1 compliance details.
