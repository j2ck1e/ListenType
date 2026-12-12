#!/bin/bash
set -euo pipefail
# Usage: ./Scripts/download-model.sh [tiny|base|small|medium|large-v3-turbo-q5_0]  (default: small)
MODEL="${1:-small}"
DEST="$HOME/Library/Application Support/ListenType"
URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-${MODEL}.bin"

mkdir -p "$DEST"
TARGET="$DEST/ggml-${MODEL}.bin"

if [ -f "$TARGET" ]; then
  echo "Модель уже скачана: $TARGET"
  exit 0
fi

echo "Скачиваю ggml-${MODEL} → $TARGET"
curl -L --fail --progress-bar "$URL" -o "$TARGET.incomplete"
mv "$TARGET.incomplete" "$TARGET"
echo "Готово. Размер: $(du -h "$TARGET" | cut -f1)"
