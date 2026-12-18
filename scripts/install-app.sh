#!/bin/bash
# 构建并安装到 /Applications/inlook.app，同时注销 build/ 目录副本的系统注册以避免回调冲突
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="$(pwd)/build/inlook.app"
DEST="/Applications/inlook.app"
BUNDLE_ID="local.inlook.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

is_running() {
  pgrep -f '/inlook\.app/Contents/MacOS/inlook' >/dev/null 2>&1
}

# 1. 构建 build/inlook.app
scripts/build-app.sh "$@"

# 2. 如果 inlook 正在运行，请求正常退出以保存草稿与本地状态
if is_running; then
  echo "正在退出运行中的 inlook..."
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in {1..20}; do
    if ! is_running; then
      break
    fi
    sleep 0.5
  done
  if is_running; then
    echo "错误：inlook 未能在 10 秒内退出，请手动按 ⌘Q 退出后重试。" >&2
    exit 1
  fi
fi

# 3. 覆盖安装到 /Applications/inlook.app（使用 ditto 保留签名与资源属性）
rm -rf "$DEST"
ditto "$SRC" "$DEST"
echo "已安装到 $DEST"

# 4. 注销 build/ 中的副本并刷新 /Applications/inlook.app 的系统注册
if [ -x "$LSREGISTER" ]; then
  "$LSREGISTER" -u "$SRC" >/dev/null 2>&1 || true
  "$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true
fi

# 5. 启动安装后的版本
open "$DEST"
