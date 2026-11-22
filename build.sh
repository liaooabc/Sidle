#!/bin/bash
# 编译 Sidle.app 并同步安装到 /Applications，后台静默重启（不会弹窗、不抢焦点）。
# 用法：./build.sh            编译 + 安装 + 重启
#       ./build.sh --no-install  只编译到 build/
#
# 注意：不删旧包（删目录会被系统权限拦，中途失败还会留下 .BC/cstemp 污染签名）。
# 做法：先把二进制编到临时文件，再逐个文件覆盖进包内，最后重签名。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/Sidle.app"
SDK="$(xcrun --show-sdk-path)"
TARGET_MIN="14.0"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Compiling"
swiftc -swift-version 5 -O -whole-module-optimization \
  -target "arm64-apple-macos$TARGET_MIN" -sdk "$SDK" \
  -module-name Orbit \
  "$ROOT"/Sources/*.swift \
  -o "$BUILD/Sidle.new"

mv -f "$BUILD/Sidle.new" "$APP/Contents/MacOS/Sidle"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"

# macOS 26+ 的新图标格式：.icon 编译成 Assets.car，系统才会按新网格渲染（不再套灰底缩小）。
echo "==> Compiling icon"
ICON_OUT="$BUILD/icon-out"
rm -rf "$ICON_OUT"
mkdir -p "$ICON_OUT"
xcrun actool --compile "$ICON_OUT" \
  --platform macosx --minimum-deployment-target "$TARGET_MIN" \
  --app-icon Sidle --output-partial-info-plist "$ICON_OUT/partial.plist" \
  "$ROOT/Resources/Sidle.icon" --errors --warnings >/dev/null
cp "$ICON_OUT/Assets.car" "$ICON_OUT/Sidle.icns" "$APP/Contents/Resources/"
rm -f "$APP/Contents/Resources/SidleDark.icns" "$APP/Contents/Resources/SidleLight.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
chmod +x "$APP/Contents/MacOS/Sidle"

# 清掉上次中断留下的签名临时文件，否则 codesign 会报 "code object is not signed at all"
rm -f "$APP/Contents/.BC."* "$APP/Contents/MacOS/.BC."* "$APP/Contents/MacOS/Sidle.cstemp" 2>/dev/null || true

echo "==> Signing ad-hoc"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP" && echo "==> Signature OK"

/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true
echo "==> Built $APP"

if [[ " $* " != *" --no-install "* ]]; then
  INSTALLED="/Applications/Sidle.app"
  pkill -x Orbit 2>/dev/null || true
  pkill -x Sidle 2>/dev/null || true
  sleep 0.4
  mkdir -p "$INSTALLED/Contents/MacOS" "$INSTALLED/Contents/Resources"
  cp "$APP/Contents/MacOS/Sidle" "$INSTALLED/Contents/MacOS/Sidle"
  cp "$APP/Contents/Info.plist" "$INSTALLED/Contents/Info.plist"
  cp "$APP/Contents/Resources/Assets.car" "$INSTALLED/Contents/Resources/"
  cp "$APP/Contents/Resources/Sidle.icns" "$INSTALLED/Contents/Resources/"
  rm -f "$INSTALLED/Contents/Resources/SidleDark.icns" "$INSTALLED/Contents/Resources/SidleLight.icns"
  printf 'APPL????' > "$INSTALLED/Contents/PkgInfo"
  rm -f "$INSTALLED/Contents/.BC."* "$INSTALLED/Contents/MacOS/.BC."* \
        "$INSTALLED/Contents/MacOS/Sidle.cstemp" 2>/dev/null || true
  codesign --force --sign - --timestamp=none "$INSTALLED"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALLED" >/dev/null 2>&1 || true
  # 旧包和新包是同一个 bundle id，留着会互踢（先启动的那个会把后启动的顶掉），装好新版就清掉。
  rm -rf "/Applications/Orbit.app"
  # accessory app，open 只把它放回后台，不会出现窗口或 Dock 图标；
  # 面板仍然靠鼠标贴边触发，不要为了「看一眼」去动指针。
  open -n "$INSTALLED"
  echo "==> Installed, running in background"
fi
