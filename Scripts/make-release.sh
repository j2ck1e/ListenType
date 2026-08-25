#!/bin/bash
# Builds a distributable zip: ListenType.app with the whisper model inside.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODEL="$HOME/Library/Application Support/ListenType/ggml-small.bin"

[ -f "$MODEL" ] || { echo "Модель не найдена: $MODEL. Запусти Scripts/download-model.sh"; exit 1; }

"$ROOT/Scripts/make-app.sh" >/dev/null

APP="$ROOT/build/ListenType.app"
cp "$MODEL" "$APP/Contents/Resources/ggml-small.bin"
codesign --force --sign - --requirements '=designated => identifier ru.jcdesign.listentype.app' "$APP"

VERSION="0.2.0"
ZIP="$ROOT/build/ListenType-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "Релиз собран: $ZIP ($(du -h "$ZIP" | cut -f1))"
