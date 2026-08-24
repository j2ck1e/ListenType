#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo "== swift build (release) =="
swift build -c release

APP="$ROOT/build/ListenType.app"
BIN="$ROOT/.build/release/ListenType"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "== app icon =="
swift "$ROOT/Scripts/make-icon.swift" "$ROOT/build" >/dev/null
iconutil -c icns "$ROOT/build/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>ListenType</string>
    <key>CFBundleIdentifier</key><string>ru.jcdesign.listentype.app</string>
    <key>CFBundleName</key><string>ListenType</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>ListenType записывает речь для преобразования в текст.</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

cp "$BIN" "$APP/Contents/MacOS/ListenType"
# Stable designated requirement: permissions (TCC) survive rebuilds.
codesign --force --sign - --requirements '=designated => identifier ru.jcdesign.listentype.app' "$APP"

echo "Готово: $APP"
echo "Запуск: open $APP"
