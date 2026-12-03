#!/bin/bash
# 编译并运行 Sidle 纯函数测试。Sources + Tests 编进同一个可执行文件；
# -D SIDLE_TESTS 关掉 Sources/App.swift 的 @main，让 Tests/main.swift 当入口。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --show-sdk-path)"
OUT="$ROOT/build/SidleTests"

mkdir -p "$ROOT/build"

echo "==> Compiling tests"
swiftc -swift-version 5 -O \
  -D SIDLE_TESTS \
  -target "arm64-apple-macos14.0" -sdk "$SDK" \
  "$ROOT"/Sources/*.swift "$ROOT"/Tests/main.swift \
  -o "$OUT"

echo "==> Running tests"
"$OUT"
