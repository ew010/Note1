#!/usr/bin/env bash
# 在 macOS 上构建简记桌面版并打包为 zip。
# 使用方式：bash macos/build_macos.sh
set -euo pipefail

cd "$(dirname "$0")/.."

if [ "$(uname -s)" != "Darwin" ]; then
  echo "macOS 版只能在 macOS 上构建（需要安装 Xcode）。" >&2
  exit 1
fi

if ! command -v flutter >/dev/null 2>&1; then
  echo "未找到 flutter，请先安装 Flutter SDK 并加入 PATH。" >&2
  exit 1
fi

flutter pub get
flutter build macos --release

RELEASE_DIR="build/macos/Build/Products/Release"
APP_PATH="$(find "$RELEASE_DIR" -maxdepth 1 -name '*.app' -print -quit)"
if [ -z "$APP_PATH" ]; then
  echo "构建完成但未在 $RELEASE_DIR 找到 .app。" >&2
  exit 1
fi

mkdir -p dist
OUT="dist/简记_macOS.zip"
rm -f "$OUT"
ditto -c -k --keepParent "$APP_PATH" "$OUT"
echo "已生成：$OUT"
echo "解压后把 .app 拖入“应用程序”即可。"
