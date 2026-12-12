#!/bin/bash
# 出对外发布的安装包：Developer ID 签名（强化运行时 + 时间戳）→ 公证 → 订书钉 → DMG。
#
#   scripts/release.sh                      要求钥匙串里有 Developer ID Application 证书，并能公证
#   scripts/release.sh --unnotarized        没有证书时出一个没公证的 DMG（下载的人要在「隐私与安全性」里放行一次）
#
# 公证凭据（二选一）：
#   NOTARY_PROFILE=<名字>                    事先用 `xcrun notarytool store-credentials <名字>` 存进钥匙串的配置
#   ASC_KEY=<.p8 路径> ASC_KEY_ID=<密钥 ID> ASC_ISSUER=<Issuer ID>   App Store Connect API 密钥
#
# 产物：build/QuotaIsland-<版本>.dmg（以及 build/IslandPals.app，已签名、已订书钉）。
set -euo pipefail
cd "$(dirname "$0")/.."

UNNOTARIZED=0
for arg in "$@"; do
  [[ "$arg" == "--unnotarized" ]] && UNNOTARIZED=1
done

scripts/build.sh
APP="build/IslandPals.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/QuotaIsland-${VERSION}.dmg"

IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ && /733XTA99M6/ {print $2; exit}')"
if [[ -z "$IDENTITY" ]]; then
  if [[ "$UNNOTARIZED" != "1" ]]; then
    echo "钥匙串里没有 Developer ID Application 证书。要先出一个没公证的包，加 --unnotarized。" >&2
    exit 1
  fi
  echo "提示：没有 Developer ID 证书，沿用 build.sh 的签名，不公证。" >&2
fi

notary_args() {
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "--keychain-profile" "$NOTARY_PROFILE"
  elif [[ -n "${ASC_KEY:-}" && -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER:-}" ]]; then
    echo "--key" "$ASC_KEY" "--key-id" "$ASC_KEY_ID" "--issuer" "$ASC_ISSUER"
  else
    return 1
  fi
}

if [[ -n "$IDENTITY" ]]; then
  ENT_DIR="$(mktemp -d)"
  trap 'rm -rf "$ENT_DIR"' EXIT
  # 主程序：没有沙盒；要给终端 / AI 软件发 Apple 事件才能跳回会话。
  cat > "$ENT_DIR/app.entitlements" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.automation.apple-events</key><true/>
</dict>
</plist>
ENT
  # 小组件：系统要求沙盒；只读 App 写给它的快照目录。
  cat > "$ENT_DIR/widget.entitlements" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
  <array>
    <string>/Library/Application Support/IslandPals/</string>
  </array>
</dict>
</plist>
ENT
  SIGN=(codesign --force --timestamp --options runtime --sign "$IDENTITY")
  "${SIGN[@]}" "$APP/Contents/MacOS/islandpals-hook"
  "${SIGN[@]}" --entitlements "$ENT_DIR/widget.entitlements" "$APP/Contents/PlugIns/IslandPalsWidgetExtension.appex"
  "${SIGN[@]}" --entitlements "$ENT_DIR/app.entitlements" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
  echo "已用 ${IDENTITY} 签名"

  if [[ "$UNNOTARIZED" != "1" ]]; then
    NA=($(notary_args)) || { echo "没有公证凭据：设 NOTARY_PROFILE，或 ASC_KEY / ASC_KEY_ID / ASC_ISSUER。" >&2; exit 1; }
    ZIP="build/IslandPals-notarize.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "提交 App 公证（通常 1–5 分钟）…"
    xcrun notarytool submit "$ZIP" "${NA[@]}" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
  fi
fi

STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/IslandPals.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "QuotaIsland" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

if [[ -n "$IDENTITY" ]]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  if [[ "$UNNOTARIZED" != "1" ]]; then
    echo "提交 DMG 公证…"
    xcrun notarytool submit "$DMG" "${NA[@]}" --wait
    xcrun stapler staple "$DMG"
    spctl -a -vv -t install "$DMG" || true
    spctl -a -vv "$APP" || true
  fi
fi
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
UPDATE="build/QuotaIsland-build${BUILD}.zip"
rm -f "$UPDATE"
ditto -c -k --keepParent "$APP" "$UPDATE"
shasum -a 256 "$DMG" "$UPDATE"
echo "正式 GitHub Release 的附件：${DMG} 和 ${UPDATE}（App 内安装需通过签名和公证验证）。"
echo "安装包：${DMG}"
