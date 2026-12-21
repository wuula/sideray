#!/usr/bin/env bash
# Build SideRay and assemble build/SideRay.app.
# Usage: scripts/build-app.sh [release|debug]
#
# Environment (all optional):
#   SIDERAY_SIGN_IDENTITY  code-signing identity (default "SideRay Dev"; releases use "SideRay Release").
#                          When set explicitly, a missing identity is an error instead of an ad-hoc fallback.
#   SIDERAY_VERSION        CFBundleShortVersionString, e.g. 0.2.0 (default: whatever Resources/Info.plist says)
#   SIDERAY_BUILD_NUMBER   CFBundleVersion (default: Resources/Info.plist)
#   SIDERAY_KEEP_RUNNING=1 don't quit a running SideRay first
#   SIDERAY_OUT            output directory (default: build)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
IDENTITY="${SIDERAY_SIGN_IDENTITY:-SideRay Dev}"
APP="${SIDERAY_OUT:-build}/SideRay.app"

swift build -c "$CONFIG" 2>&1 | { grep -v "ld: warning: search path" || true; }
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
[[ -x "$BIN_DIR/SideRay" ]] || { echo "build failed: $BIN_DIR/SideRay missing" >&2; exit 1; }

# Quit a running instance so the new binary is picked up.
if [[ -z "${SIDERAY_KEEP_RUNNING:-}" ]]; then
  osascript -e 'tell application id "com.sideray.app" to quit' >/dev/null 2>&1 || true
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/SideRay" "$APP/Contents/MacOS/SideRay"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # regenerate with scripts/make-icon.sh
cp -R Resources/*.lproj "$APP/Contents/Resources/"
[[ -n "${SIDERAY_VERSION:-}" ]] && plutil -replace CFBundleShortVersionString -string "$SIDERAY_VERSION" "$APP/Contents/Info.plist"
[[ -n "${SIDERAY_BUILD_NUMBER:-}" ]] && plutil -replace CFBundleVersion -string "$SIDERAY_BUILD_NUMBER" "$APP/Contents/Info.plist"

# A stable signing identity keeps TCC grants (Screen Recording, Accessibility) across rebuilds and updates.
# Ad-hoc signatures change every build, so macOS would forget the permissions each time.
if security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
  codesign --force --sign "$IDENTITY" --identifier com.sideray.app "$APP"
  echo "signed with \"$IDENTITY\""
elif [[ -n "${SIDERAY_SIGN_IDENTITY:-}" ]]; then
  echo "error: signing identity \"$IDENTITY\" not found (see scripts/create-release-cert.sh)" >&2
  exit 1
else
  codesign --force --sign - --identifier com.sideray.app "$APP"
  echo "warning: \"$IDENTITY\" identity not found — ad-hoc signed; permissions will reset on every rebuild."
  echo "         run scripts/create-dev-cert.sh once to fix."
fi

echo "built $APP ($(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist"))  →  open $APP"
