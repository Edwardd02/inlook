#!/bin/bash
# 生成可公开分发的 build/release/inlook-<版本>-macos.zip 和校验和。
# 从已提交的 HEAD 做干净克隆再构建，因此本机的 Config/*.env（Google、Microsoft 客户端 ID）不会进入安装包；
# 使用临时签名，因为开发证书里含有个人姓名或邮箱。打包前再逐项检查，发现泄漏立即中止。
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)

die() { echo "错误：$*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || die "工作区有未提交的修改，请先提交。"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone --quiet --no-hardlinks "$ROOT" "$work/inlook"
cd "$work/inlook"
[ -z "$(find Config -name '*.env')" ] || die "仓库里含有 Config/*.env。"

env -u INLOOK_GOOGLE_CLIENT_ID -u INLOOK_MICROSOFT_CLIENT_ID SIGN_IDENTITY=- \
  scripts/build-app.sh --arch arm64 --arch x86_64

APP="$work/inlook/build/inlook.app"
PLIST="$APP/Contents/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")

echo "检查安装包…"
for key in InlookGoogleClientID InlookMicrosoftClientID CFBundleURLTypes; do
  if /usr/libexec/PlistBuddy -c "Print :$key" "$PLIST" >/dev/null 2>&1; then die "Info.plist 含有 $key。"; fi
done
# 与本机实际配置的值逐一比对；只报告文件名，不显示值
for file in "$ROOT"/Config/*.env; do
  [ -f "$file" ] || continue
  while IFS= read -r value; do
    [ "${#value}" -ge 8 ] || continue
    if grep -rqaF -- "$value" "$APP"; then die "安装包含有 $(basename "$file") 中的值。"; fi
  done < <(grep -E '^[[:space:]]*[A-Za-z_]+=' "$file" | cut -d= -f2- | tr -d "\"' \t\r")
done
if grep -rqaE '[0-9]{6,}-[a-z0-9]{20,}\.apps\.googleusercontent\.com|GOCSPX-' "$APP"; then die "安装包含有 Google 客户端信息。"; fi
if grep -rqaF -- "$HOME" "$APP"; then die "安装包含有本机用户目录路径。"; fi
for exe in inlook inlook-mcp; do
  for arch in arm64 x86_64; do
    lipo "$APP/Contents/MacOS/$exe" -verify_arch "$arch" || die "$exe 缺少 $arch。"
  done
done
codesign --verify --deep --strict "$APP" || die "签名无效。"
signature=$(codesign -dvv "$APP" 2>&1)
[[ "$signature" == *"Signature=adhoc"* && "$signature" != *"Authority="* ]] || die "签名含有个人证书。"

OUT="$ROOT/build/release"
ZIP="inlook-$VERSION-macos.zip"
mkdir -p "$OUT"
rm -f "$OUT/$ZIP" "$OUT/$ZIP.sha256"
ditto -c -k --norsrc --keepParent "$APP" "$OUT/$ZIP"
(cd "$OUT" && shasum -a 256 "$ZIP" | tee "$ZIP.sha256")
echo "已生成 build/release/$ZIP（通过全部检查）"
