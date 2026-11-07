#!/bin/bash
# 构建 MusicBar.app
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

APP_NAME="MusicBar"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macosx14.0"

echo "==> 清理"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 生成图标"
if [ ! -f "$ROOT/Resources/AppIcon.icns" ]; then
  rm -rf "$BUILD_DIR/AppIcon.iconset"
  swift "$ROOT/Scripts/gen_icon.swift" "$BUILD_DIR/AppIcon.iconset" >/dev/null
  iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$ROOT/Resources/AppIcon.icns"
fi
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "==> 编译 Swift"
swiftc \
  -O -whole-module-optimization \
  -swift-version 5 \
  -target "$TARGET" \
  -sdk "$SDK" \
  -o "$APP/Contents/MacOS/$APP_NAME" \
  "$ROOT"/Sources/MusicBar/*.swift

echo "==> 打包"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> 签名 (ad-hoc)"
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1

echo "==> 完成: $APP"
echo "$APP"
