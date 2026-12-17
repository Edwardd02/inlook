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
