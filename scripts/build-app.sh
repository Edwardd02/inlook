#!/bin/bash
# 构建并打包 build/inlook.app（research.md R14）
set -euo pipefail
cd "$(dirname "$0")/.."

swift build "$@" -c release --product inlook
swift build "$@" -c release --product inlook-mcp

APP=build/inlook.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build "$@" -c release --show-bin-path)/inlook" "$APP/Contents/MacOS/inlook"
# AI 客户端以 stdio 启动的转发程序（spec 008 contracts/bridge.md）
cp "$(swift build "$@" -c release --show-bin-path)/inlook-mcp" "$APP/Contents/MacOS/inlook-mcp"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/inlook.icns "$APP/Contents/Resources/inlook.icns"
# SwiftPM's Bundle.module looks for this resource bundle inside Bundle.main.
RESOURCE_BUNDLE="$(swift build "$@" -c release --show-bin-path)/inlook_MyMailCore.bundle"
cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"

# Google 登录客户端 ID（research.md R206）：环境变量优先，其次 Config/google-oauth.env；格式由应用校验
CLIENT_ID="${INLOOK_GOOGLE_CLIENT_ID:-}"
if [ -z "$CLIENT_ID" ] && [ -f Config/google-oauth.env ]; then
  CLIENT_ID=$(grep -E '^[[:space:]]*GOOGLE_CLIENT_ID=' Config/google-oauth.env | tail -1 | cut -d= -f2- | tr -d '[:space:]"'"'"'' || true)
fi
if [[ "$CLIENT_ID" =~ ^([0-9]+-[a-zA-Z0-9]+)\.apps\.googleusercontent\.com$ ]]; then
  SCHEME="com.googleusercontent.apps.${BASH_REMATCH[1]}"
  /usr/libexec/PlistBuddy -c "Add :InlookGoogleClientID string $CLIENT_ID" "$APP/Contents/Info.plist"
  plutil -insert CFBundleURLTypes -json "[{\"CFBundleURLName\":\"Google OAuth\",\"CFBundleTypeRole\":\"Editor\",\"CFBundleURLSchemes\":[\"$SCHEME\"]}]" "$APP/Contents/Info.plist"
  echo "已写入 Google 登录客户端"
else
  echo "提示：未配置 Google 登录（Config/google-oauth.env），Gmail 将使用应用专用密码"
fi

# Microsoft 公共客户端配置；只保存公开客户端 ID，不需要客户端密钥。
MS_CLIENT_ID="${INLOOK_MICROSOFT_CLIENT_ID:-}"
if [ -z "$MS_CLIENT_ID" ] && [ -f Config/microsoft-oauth.env ]; then
  MS_CLIENT_ID=$(sed -n 's/^[[:space:]]*MICROSOFT_CLIENT_ID=//p' Config/microsoft-oauth.env | tail -1 | tr -d '[:space:]')
fi
if [[ "$MS_CLIENT_ID" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
  /usr/libexec/PlistBuddy -c "Add :InlookMicrosoftClientID string $MS_CLIENT_ID" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes array' "$APP/Contents/Info.plist" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes:0 dict' "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes:0:CFBundleURLName string Microsoft OAuth' "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes:0:CFBundleURLSchemes array' "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string msauth.local.inlook.app' "$APP/Contents/Info.plist"
  echo "已写入 Microsoft 登录客户端"
else
  echo "提示：未配置 Microsoft 登录（Config/microsoft-oauth.env）"
fi

# 优先使用 Apple Development 证书：签名稳定后，钥匙串的“始终允许”在重新编译后依然有效
IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Apple Development" | sed -E 's/^ *[0-9]+\) ([0-9A-F]+) .*/\1/' || true)
fi
if [ -n "$IDENTITY" ]; then
  # 包内的辅助程序要先单独签名，再签整个应用
  codesign --force --options runtime --sign "$IDENTITY" "$APP/Contents/MacOS/inlook-mcp" >/dev/null
  codesign --force --options runtime --sign "$IDENTITY" "$APP" >/dev/null
  if [ "$IDENTITY" = "-" ]; then echo "已使用临时签名"; else echo "已使用开发证书签名"; fi
else
  codesign --force --sign - "$APP/Contents/MacOS/inlook-mcp" >/dev/null
  codesign --force --sign - "$APP" >/dev/null
  echo "提示：未找到 Apple Development 证书，已使用临时签名；每次重新编译后钥匙串都会再次询问是否允许访问。"
fi
echo "已生成 $APP"
