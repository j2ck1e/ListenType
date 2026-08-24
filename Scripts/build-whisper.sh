#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Vendor/whisper.cpp"
BUILD="$ROOT/.build-whisper"
OUT="$ROOT/Vendor"

echo "== Configure whisper.cpp (Metal embedded, static) =="
cmake -S "$SRC" -B "$BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DGGML_METAL=ON \
  -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_BLAS=OFF \
  -DGGML_OPENMP=OFF \
  -DWHISPER_BUILD_EXAMPLES=OFF \
  -DWHISPER_BUILD_TESTS=OFF \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0

echo "== Build =="
cmake --build "$BUILD" --config Release --target whisper -j "$(sysctl -n hw.ncpu)"

echo "== Install into Vendor/ =="
mkdir -p "$OUT/lib" "$OUT/include"
cp "$BUILD/src/libwhisper.a" "$OUT/lib/"
for f in "$BUILD"/ggml/src/libggml*.a "$BUILD"/ggml/src/ggml-metal/libggml-metal.a; do
  cp "$f" "$OUT/lib/"
done
cp "$SRC/include/whisper.h" "$OUT/include/"
cp "$SRC/ggml/include/"*.h "$OUT/include/"

cat > "$OUT/include/module.modulemap" <<'EOF'
module WhisperC {
    header "whisper.h"
    export *
}
EOF

echo "== Installed =="
ls -la "$OUT/lib" "$OUT/include"
