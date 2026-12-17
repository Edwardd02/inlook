#!/bin/bash
# 构建并打包 build/inlook.app（research.md R14）
set -euo pipefail
cd "$(dirname "$0")/.."

swift build "$@" -c release --product inlook

APP=build/inlook.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build "$@" -c release --show-bin-path)/inlook" "$APP/Contents/MacOS/inlook"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/inlook.icns "$APP/Contents/Resources/inlook.icns"

# 优先使用 Apple Development 证书：签名稳定后，钥匙串的“始终允许”在重新编译后依然有效
IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Apple Development" | sed -E 's/^ *[0-9]+\) ([0-9A-F]+) .*/\1/' || true)
fi
if [ -n "$IDENTITY" ]; then
  codesign --force --options runtime --sign "$IDENTITY" "$APP" >/dev/null
  echo "已使用 Apple Development 证书签名"
else
  codesign --force --sign - "$APP" >/dev/null
  echo "提示：未找到 Apple Development 证书，已使用临时签名；每次重新编译后钥匙串都会再次询问是否允许访问。"
fi
echo "已生成 $APP"
