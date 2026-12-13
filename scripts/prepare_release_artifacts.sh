#!/usr/bin/env bash
set -e

VERSION="${1:-unknown}"
ARTIFACTS_DIR="pkg/artifacts"
WASM_DIR="${ARTIFACTS_DIR}/wasm"

mkdir -p "${WASM_DIR}"
if [ ! -f zig-out/wasm/mufiz.wasm ]; then
    zig build wasm
fi
cp zig-out/wasm/mufiz.wasm "${WASM_DIR}/"

cat > "${WASM_DIR}/README.md" <<'WASM_README'
# MufiZ WebAssembly

`mufiz.wasm` is the MufiZ command-line interpreter for WASI Preview 1.

```sh
wasmtime run --dir . mufiz.wasm -r main.mufi
wasmtime run --dir . mufiz.wasm -r main.mufi --output-file log.txt
```

For browser use, provide a WASI Preview 1 host with the script in its virtual
filesystem. Capture stdout for script output and stderr for diagnostics.
WASM_README

(cd "${ARTIFACTS_DIR}" && zip -r "../mufiz-wasm-${VERSION}.zip" wasm/mufiz.wasm wasm/README.md)

cat > pkg/ARTIFACTS.md <<MANIFEST
# MufiZ v${VERSION} release artifacts

The platform-specific CLI packages are available as ZIP, Debian, and RPM
archives. The \`mufiz-wasm-${VERSION}.zip\` archive contains the WASI CLI and
usage instructions.

## ZIP checksums (SHA256)

\`\`\`
$(cd pkg && (sha256sum *.zip 2>/dev/null || shasum -a 256 *.zip))
\`\`\`
MANIFEST
