#!/bin/bash
# 编译 Slide.app 并同步安装到 /Applications，后台静默重启（不会弹窗、不抢焦点）。
# 用法：./build.sh            编译 + 安装 + 重启
#       ./build.sh --no-install  只编译到 build/
#       ./build.sh --test        先跑纯函数测试，失败即中止（可与 --no-install 组合）
#
# 注意：不删旧包（删目录会被系统权限拦，中途失败还会留下 .BC/cstemp 污染签名）。
# 做法：先把二进制编到临时文件，再逐个文件覆盖进包内，最后重签名。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/Slide.app"
SDK="$(xcrun --show-sdk-path)"
TARGET_MIN="14.0"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# 可选测试开关：默认不跑，不拖慢日常编译装机；带 --test 时先跑纯函数测试，
# 失败（run.sh 非零退出）由 set -e 直接中止，不会继续装包。
if [[ " $* " == *" --test "* ]]; then
  "$ROOT/Tests/run.sh"
fi

echo "==> Compiling"
swiftc -swift-version 5 -O -whole-module-optimization \
  -target "arm64-apple-macos$TARGET_MIN" -sdk "$SDK" \
  -module-name Orbit \
  "$ROOT"/Sources/*.swift \
  -o "$BUILD/Slide.new"

mv -f "$BUILD/Slide.new" "$APP/Contents/MacOS/Slide"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"

# en.lproj 放 Localizable.strings：L() 查不到时原样返回中文 key，
# 所以中文界面不需要 zh.lproj，英文模式才走这张表。
if [ -f "$ROOT/Resources/en.lproj/Localizable.strings" ]; then
  mkdir -p "$APP/Contents/Resources/en.lproj"
  cp "$ROOT/Resources/en.lproj/Localizable.strings" "$APP/Contents/Resources/en.lproj/"
  echo "  英文文案 $(grep -c '^"' "$ROOT/Resources/en.lproj/Localizable.strings") 条"
  # warn-only：缺翻译只告警不阻断构建（set -e 下用 || true 兜住）
  python3 "$ROOT/tools/check_localization.py" || true
fi

# macOS 26+ 新图标格式：.icon（SVG 矢量图层）用 Xcode 的 actool 编成 Assets.car，
# 系统按新网格渲染、深浅自动切换，圆盘不会被归一化缩小（对齐 Sentry 的做法）。
# 输出先写 /tmp：直接在「文稿」下写会被 BOMStorageCompact 沙箱拦，留下半成品。
echo "==> Compiling icon"
ICON_OUT="$(mktemp -d)/icon-out"
mkdir -p "$ICON_OUT"
if ! DEVELOPER_DIR=/Applications/Xcode.app xcrun actool --compile "$ICON_OUT" \
  --platform macosx --minimum-deployment-target 26.0 \
  --app-icon SidleIcon --output-partial-info-plist "$ICON_OUT/partial.plist" \
  "$ROOT/Resources/SidleIcon.icon" >"$BUILD/actool.log" 2>&1; then
  sed -n '1,12p' "$BUILD/actool.log"
  echo "==> 图标编译失败，中止"
  exit 1
fi
# 只装 Assets.car（含 Aqua/DarkAqua/Tinted 三套）；actool 顺带出的 icns 只有浅色一套，
# 留在包里会在某些场合顶上来，导致深浅切换时跳出另一个图标。
cp "$ICON_OUT/Assets.car" "$APP/Contents/Resources/"
rm -f "$APP/Contents/Resources/Sidle.icns" \
      "$APP/Contents/Resources/SidleDark.icns" "$APP/Contents/Resources/SidleLight.icns"
# 打赏用的收款码（微信 + 支付宝圆角方卡，设置「关于」页弹窗显示）
cp "$ROOT/Resources/QR-WeChat.png" "$ROOT/Resources/QR-Alipay.png" "$APP/Contents/Resources/"
rm -f "$APP/Contents/Resources/WeChatPay.jpg" "$APP/Contents/Resources/WeChatPay-round.png"
printf 'APPL????' > "$APP/Contents/PkgInfo"
chmod +x "$APP/Contents/MacOS/Slide"

# 清掉上次中断留下的签名临时文件，否则 codesign 会报 "code object is not signed at all"
rm -f "$APP/Contents/.BC."* "$APP/Contents/MacOS/.BC."* "$APP/Contents/MacOS/Slide.cstemp" 2>/dev/null || true

echo "==> Signing ad-hoc"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP" && echo "==> Signature OK"

/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true
echo "==> Built $APP"

if [[ " $* " != *" --no-install "* ]]; then
  INSTALLED="/Applications/Slide.app"
  pkill -x Orbit 2>/dev/null || true
  pkill -x Slide 2>/dev/null || true
  pkill -x Sidle 2>/dev/null || true
  sleep 0.4
  mkdir -p "$INSTALLED/Contents/MacOS" "$INSTALLED/Contents/Resources"
  cp "$APP/Contents/MacOS/Slide" "$INSTALLED/Contents/MacOS/Slide"
  cp "$APP/Contents/Info.plist" "$INSTALLED/Contents/Info.plist"
  cp "$APP/Contents/Resources/Assets.car" "$INSTALLED/Contents/Resources/"
  if [ -f "$APP/Contents/Resources/en.lproj/Localizable.strings" ]; then
    mkdir -p "$INSTALLED/Contents/Resources/en.lproj"
    cp "$APP/Contents/Resources/en.lproj/Localizable.strings" "$INSTALLED/Contents/Resources/en.lproj/"
  fi
  cp "$APP/Contents/Resources/QR-WeChat.png" "$APP/Contents/Resources/QR-Alipay.png" "$INSTALLED/Contents/Resources/"
  rm -f "$INSTALLED/Contents/Resources/WeChatPay.jpg" "$INSTALLED/Contents/Resources/WeChatPay-round.png"
  rm -f "$INSTALLED/Contents/Resources/Sidle.icns" \
        "$INSTALLED/Contents/Resources/SidleDark.icns" "$INSTALLED/Contents/Resources/SidleLight.icns"
  printf 'APPL????' > "$INSTALLED/Contents/PkgInfo"
  rm -f "$INSTALLED/Contents/.BC."* "$INSTALLED/Contents/MacOS/.BC."* \
        "$INSTALLED/Contents/MacOS/Slide.cstemp" 2>/dev/null || true
  codesign --force --sign - --timestamp=none "$INSTALLED"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALLED" >/dev/null 2>&1 || true
  # 旧名字的 app 留着会和新包并列、且 bundle id 相同会互踢。移到废纸篓（可恢复），不直接删。
  if [ -d "/Applications/Sidle.app" ]; then
    mv "/Applications/Sidle.app" "$HOME/.Trash/Sidle.app.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  fi
  rm -rf "/Applications/Orbit.app"
  # accessory app，open 只把它放回后台，不会出现窗口或 Dock 图标；
  # 面板仍然靠鼠标贴边触发，不要为了「看一眼」去动指针。
  open -n "$INSTALLED"
  echo "==> Installed, running in background"
fi
