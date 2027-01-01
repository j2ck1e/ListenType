#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Vendor/tinyasr"
OUT="$ROOT/Vendor"

echo "== Build tinyasr (static C API) =="
cargo build --manifest-path "$SRC/Cargo.toml" --release --features c-api

echo "== Install into Vendor/ =="
mkdir -p "$OUT/lib" "$OUT/tinyasr-include"
cp "$SRC/target/release/libtinyasr.a" "$OUT/lib/"
cp "$SRC/include/tinyasr.h" "$SRC/include/tinylid.h" "$OUT/tinyasr-include/"

cat > "$OUT/tinyasr-include/module.modulemap" <<'EOF'
module TinyASRC {
    header "tinyasr.h"
    header "tinylid.h"
    export *
}
EOF

echo "== Installed =="
ls -la "$OUT/lib/libtinyasr.a" "$OUT/tinyasr-include"
