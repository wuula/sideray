#!/usr/bin/env bash
# Regenerate Resources/AppIcon.icns from scripts/make-icon.swift (the icon is drawn in code, like the avatar).
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swift scripts/make-icon.swift "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
cp "$TMP/AppIcon.iconset/icon_512x512@2x.png" docs/icon.png
echo "wrote Resources/AppIcon.icns and docs/icon.png"
