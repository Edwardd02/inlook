#!/bin/bash
# 构建并安装到 /Applications/inlook.app，同时注销 build/ 目录副本的系统注册以避免回调冲突
set -euo pipefail

BUNDLE_ID="local.inlook.app"
# 主程序可执行文件路径的结尾；同目录的 inlook-mcp 是 AI 客户端启动的辅助进程，不算 inlook 在运行
MAIN_EXE="/inlook.app/Contents/MacOS/inlook"

# 比较可执行文件路径本身，不看命令行参数。读不到进程列表时按“在运行”处理，以免覆盖使用中的应用
is_running() {
  local list path
  list=$(ps -axo comm=) || return 0
  while IFS= read -r path; do
    [[ "$path" == *"$MAIN_EXE" ]] && return 0
  done <<< "$list"
  return 1
}

# 请求正常退出以保存草稿与本地状态，最多等 10 秒；不强制结束
quit_app() {
  is_running || return 0
  echo "正在退出运行中的 inlook..."
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in {1..20}; do
    is_running || return 0
    sleep 0.5
  done
  is_running || return 0
  echo "错误：inlook 未能在 10 秒内退出，请手动按 ⌘Q 退出后重试。" >&2
  return 1
}

main() {
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
  local src dest lsregister
  src="$(pwd)/build/inlook.app"
  dest="/Applications/inlook.app"
  lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

  # 1. 构建 build/inlook.app
  scripts/build-app.sh "$@"

  # 2. 如果 inlook 正在运行，先正常退出；退不掉就停止安装
  quit_app

  # 3. 覆盖安装到 /Applications/inlook.app（使用 ditto 保留签名与资源属性）
  rm -rf "$dest"
  ditto "$src" "$dest"
  echo "已安装到 $dest"

  # 4. 注销 build/ 中的副本并刷新 /Applications/inlook.app 的系统注册
  if [ -x "$lsregister" ]; then
    "$lsregister" -u "$src" >/dev/null 2>&1 || true
    "$lsregister" -f "$dest" >/dev/null 2>&1 || true
  fi

  # 5. 启动安装后的版本
  open "$dest"
}

# 被 scripts/test-install-app.sh 加载时只提供函数，不安装
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
