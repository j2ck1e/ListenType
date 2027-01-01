#!/bin/bash
# Builds a distributable macOS zip: ListenType-<version>-macos-arm64.zip.
# Pass --with-model to embed ggml-small.bin inside the app bundle.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-0.5.1}"
WITH_MODEL=0

for arg in "$@"; do
  case "$arg" in
    --with-model) WITH_MODEL=1 ;;
  esac
done

"$ROOT/Scripts/make-app.sh" >/dev/null

APP="$ROOT/build/ListenType.app"
if [ "$WITH_MODEL" -eq 1 ]; then
  MODEL="$HOME/Library/Application Support/ListenType/ggml-small.bin"
  [ -f "$MODEL" ] || { echo "Модель не найдена: $MODEL. Запусти Scripts/download-model.sh"; exit 1; }
  cp "$MODEL" "$APP/Contents/Resources/ggml-small.bin"
  codesign --force --sign - --requirements '=designated => identifier ru.jcdesign.listentype.app' "$APP"
fi

ZIP="$ROOT/build/ListenType-$VERSION-macos-arm64.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "Релиз собран: $ZIP ($(du -h "$ZIP" | cut -f1))"
