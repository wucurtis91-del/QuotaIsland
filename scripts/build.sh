#!/bin/bash
# 编译并打包成标准 macOS 软件 IslandPals.app（带专属应用图标、原生桌面小组件与可选 DMG 安装包）。
#   scripts/build.sh            只打包到 build/IslandPals.app
#   scripts/build.sh --install  打包、装到 /Applications/IslandPals.app 并启动
#   scripts/build.sh --dmg      另外生成 build/QuotaIsland-<版本>.dmg 安装镜像
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product IslandPals
swift build -c release --product islandpals-hook
swift build -c release --product IslandPalsWidgetExtension
BIN="$(swift build -c release --show-bin-path)"

APP="build/IslandPals.app"
WIDGET_APPEX="$APP/Contents/PlugIns/IslandPalsWidgetExtension.appex"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WIDGET_APPEX/Contents/MacOS"
cp "$BIN/IslandPals" "$APP/Contents/MacOS/IslandPals"
cp "$BIN/islandpals-hook" "$APP/Contents/MacOS/islandpals-hook"
# 小组件二进制的 SDK 标记：swift build 出来是 sdk 14.0，系统小组件守护进程 (chronod) 会据此认定
# 「不支持着色/单色渲染」(supportsAccentedContent = NO)，桌面上就可能画成空白。签名前改写成当前 SDK 版本。
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
if [[ -n "$SDK_VERSION" ]] && xcrun vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace \
     -output "$WIDGET_APPEX/Contents/MacOS/IslandPalsWidgetExtension" "$BIN/IslandPalsWidgetExtension" 2>/dev/null; then
  :
else
  echo "提示：vtool 改写 SDK 标记失败，按原样拷贝小组件二进制" >&2
  cp "$BIN/IslandPalsWidgetExtension" "$WIDGET_APPEX/Contents/MacOS/IslandPalsWidgetExtension"
fi

cp scripts/report_work_children.py "$APP/Contents/Resources/report_work_children.py"

if [[ -f "Resources/AppIcon.icns" ]]; then
  cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
if [[ -f "Resources/AppIcon.png" ]]; then
  cp "Resources/AppIcon.png" "$APP/Contents/Resources/AppIcon.png"
fi
if [[ -d "Resources/Mascots" ]]; then
  mkdir -p "$APP/Contents/Resources/Mascots"
  cp Resources/Mascots/*.json "$APP/Contents/Resources/Mascots/"
fi

VERSION="0.3.2"
BUILD="82"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.keao.islandpals</string>
  <key>CFBundleName</key><string>IslandPals</string>
  <key>CFBundleDisplayName</key><string>IslandPals</string>
  <key>LSHasLocalizedDisplayName</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>IslandPals</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>com.keao.islandpals.link</string>
    <key>CFBundleURLSchemes</key><array><string>islandpals</string></array>
  </dict></array>
  <key>NSAppleEventsUsageDescription</key><string>QuotaIsland 需要切换终端或 AI 桌面软件标签页以一键跳转会话。</string>
</dict>
</plist>
PLIST

# 对外的名字是 QuotaIsland（中文：额度岛）。包名、安装路径、bundle id 都不改，
# 靠本地化显示名让访达、启动台、系统设置显示 QuotaIsland（基础 CFBundleDisplayName 必须等于文件名才会生效）。
for LPROJ in en zh-Hans zh-Hant; do
  mkdir -p "$APP/Contents/Resources/$LPROJ.lproj"
  cat > "$APP/Contents/Resources/$LPROJ.lproj/InfoPlist.strings" <<STRINGS
CFBundleDisplayName = "QuotaIsland";
CFBundleName = "QuotaIsland";
STRINGS
done

cat > "$WIDGET_APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.keao.islandpals.widget</string>
  <key>CFBundleName</key><string>IslandPalsWidgetExtension</string>
  <key>CFBundleDisplayName</key><string>QuotaIsland</string>
  <key>CFBundleExecutable</key><string>IslandPalsWidgetExtension</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
  </dict>
</dict>
</plist>
PLIST

WIDGET_ENT="build/widget.entitlements"
cat > "$WIDGET_ENT" <<ENT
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

SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}')"
SIGN_ID="${SIGN_ID:--}"
codesign --force --sign "$SIGN_ID" "$APP/Contents/MacOS/islandpals-hook"
codesign --force --sign "$SIGN_ID" --entitlements "$WIDGET_ENT" "$WIDGET_APPEX"
codesign --force --sign "$SIGN_ID" "$APP"
rm -f "$WIDGET_ENT"
echo "打包好了：${APP}（签名：${SIGN_ID}）"

DO_INSTALL=0
DO_DMG=0
for arg in "$@"; do
  [[ "$arg" == "--install" ]] && DO_INSTALL=1
  [[ "$arg" == "--dmg" ]] && DO_DMG=1
done

if [[ "$DO_DMG" == "1" ]]; then
  DMG="build/QuotaIsland-${VERSION}.dmg"
  STAGE="$(mktemp -d)"
  cp -R "$APP" "$STAGE/IslandPals.app"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  hdiutil create -volname "QuotaIsland" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
  rm -rf "$STAGE"
  echo "生成安装包：${DMG}"
fi

if [[ "$DO_INSTALL" == "1" ]]; then
  DEST="/Applications/IslandPals.app"
  pkill -x IslandPals 2>/dev/null && sleep 0.5 || true
  # 旧的小组件扩展进程不会自己退出：不杀掉的话，系统小组件守护进程 (chronod) 会继续向旧进程要内容，
  # 新装的小组件代码根本没被运行（桌面上的小组件停在旧样子或空白）。
  pkill -x IslandPalsWidgetExtension 2>/dev/null || true
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  # 清理旧的 ~/Applications 副本，避免 Spotlight / 启动台出现两个重复应用
  if [[ -d "$HOME/Applications/IslandPals.app" ]]; then
    pluginkit -r "$HOME/Applications/IslandPals.app/Contents/PlugIns/IslandPalsWidgetExtension.appex" 2>/dev/null || true
    rm -rf "$HOME/Applications/IslandPals.app"
  fi
  touch "$DEST"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" 2>/dev/null || true
  pluginkit -a "$DEST/Contents/PlugIns/IslandPalsWidgetExtension.appex" 2>/dev/null || true
  open -g "$DEST"
  echo "装好并打开了：${DEST}"
fi
