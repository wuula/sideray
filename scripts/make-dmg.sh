#!/usr/bin/env bash
# Package build/SideRay.app into build/SideRay-<version>.dmg (drag-to-Applications layout) + .sha256.
# Usage: scripts/make-dmg.sh            (run scripts/build-app.sh first)
# Signs the .dmg with the same identity as the app when SIDERAY_SIGN_IDENTITY is available.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${SIDERAY_OUT:-build}"
APP="$OUT/SideRay.app"
[[ -d "$APP" ]] || { echo "missing $APP — run scripts/build-app.sh first" >&2; exit 1; }
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
DMG="$OUT/SideRay-$VERSION.dmg"
IDENTITY="${SIDERAY_SIGN_IDENTITY:-SideRay Dev}"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/打不开？看这里 (How to open).txt" <<'EOF'
SideRay 没有经过 Apple 公证（需要付费的开发者账号），第一次打开时 macOS 会拦一下。放行一次就好：

1. 把 SideRay 拖进“应用程序”文件夹。
2. 双击打开 SideRay，看到“无法验证开发者”的提示时点“完成”。
3. 打开“系统设置 → 隐私与安全性”，拉到最下面，在 SideRay 那一行点“仍要打开”，输入密码确认。
4. 之后就能正常打开了；以后更新也不用重新授权屏幕录制等权限。

代码完全开源，你也可以按项目 GitHub 页面上 README 的说明自己从源码构建。

---

SideRay is not notarized by Apple (that requires a paid developer account), so macOS blocks the first launch.
Allow it once:

1. Drag SideRay into Applications.
2. Open it; when macOS says it can't verify the developer, click "Done".
3. Open System Settings → Privacy & Security, scroll down, click "Open Anyway" next to SideRay, confirm.
4. From then on it opens normally, and updates keep your Screen Recording / Accessibility permissions.
EOF

rm -f "$DMG" "$DMG.sha256"
hdiutil create -quiet -volname "SideRay $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
if security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
  codesign --force --sign "$IDENTITY" "$DMG"
fi
(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "built $DMG"
cat "$DMG.sha256"
