#!/usr/bin/env bash
set -e

VERSION="${1:-unknown}"
ARTIFACTS_DIR="pkg/artifacts"
WASM_DIR="${ARTIFACTS_DIR}/wasm"

mkdir -p "${WASM_DIR}"
for artifact in mufiz.wasm repl.wasm; do
    if [ ! -s "zig-out/wasm/${artifact}" ]; then
        echo "Missing zig-out/wasm/${artifact}. Run zig build wasm first." >&2
        exit 1
    fi
    cp "zig-out/wasm/${artifact}" "${WASM_DIR}/"
done

cat > "${WASM_DIR}/README.md" <<'WASM_README'
# MufiZ WebAssembly

`mufiz.wasm` is the MufiZ command-line interpreter for WASI Preview 1.
`repl.wasm` exposes the persistent Mufi Studio REPL ABI and uses the same
compiler revision.

```sh
wasmtime run --dir . mufiz.wasm main.mufi
wasmtime run --dir . mufiz.wasm main.mufi --output-file log.txt
```

For browser use, provide a WASI Preview 1 host with the script in its virtual
filesystem. Capture stdout for script output and stderr for diagnostics.
WASM_README

python3 - "${WASM_DIR}" "${VERSION}" <<'PYTHON'
import hashlib
import json
import os
from pathlib import Path
import sys

directory = Path(sys.argv[1])
assets = {}
for name in ("mufiz.wasm", "repl.wasm"):
    data = (directory / name).read_bytes()
    if data[:8] != b"\0asm\x01\0\0\0":
        raise SystemExit(f"{name} is not a WebAssembly module")
    assets[name] = {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)}

manifest = {
    "schemaVersion": 1,
    "version": sys.argv[2],
    "commit": os.environ.get("GITHUB_SHA"),
    "replAbiVersion": 1,
    "assets": assets,
}
(directory / "wasm-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
PYTHON

(cd "${ARTIFACTS_DIR}" && zip -r "../mufiz-wasm-${VERSION}.zip" wasm/mufiz.wasm wasm/repl.wasm wasm/wasm-manifest.json wasm/README.md)

cat > pkg/ARTIFACTS.md <<MANIFEST
# MufiZ v${VERSION} release artifacts

The platform-specific CLI packages are available as ZIP, Debian, and RPM
archives. The \`mufiz-wasm-${VERSION}.zip\` archive contains the WASI CLI, matching Studio REPL, and usage instructions.
Both modules and their checksum manifest are also individual release assets.

## ZIP checksums (SHA256)

\`\`\`
$(cd pkg && (sha256sum *.zip 2>/dev/null || shasum -a 256 *.zip))
\`\`\`
MANIFEST
