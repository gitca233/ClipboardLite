#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$ROOT_DIR/dist/ClipboardLite.app"

swift build -c release

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$ROOT_DIR/.build/release/ClipboardLite" "$APP_DIR/Contents/MacOS/ClipboardLite"
cp "$ROOT_DIR/Packaging/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ROOT_DIR/Assets/ClipboardLite.icns" "$APP_DIR/Contents/Resources/ClipboardLite.icns"
chmod +x "$APP_DIR/Contents/MacOS/ClipboardLite"

echo "$APP_DIR"
