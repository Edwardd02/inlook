#!/bin/bash
# install-app.sh 退出检测的回归验证。只用临时目录里的假进程，不构建、不安装，也不碰正在使用的 inlook
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/install-app.sh

TMP=$(mktemp -d)
PIDS=()
cleanup() {
  for pid in ${PIDS[@]+"${PIDS[@]}"}; do kill -9 "$pid" 2>/dev/null || true; done
  rm -rf "$TMP"
}
trap cleanup EXIT

FAILED=0
check() { # 说明 期望退出码 命令…
  local name=$1 want=$2 got=0
  shift 2
  "$@" >"$TMP/out" 2>&1 || got=$?
  if [ "$got" = "$want" ]; then echo "✔ $name"; else echo "✘ $name（期望 $want，实际 $got）"; FAILED=1; fi
}

# 应用默认路径：用假的进程列表
(
  ps() { printf '%s\n' "$LIST"; }
  LIST=$'/sbin/launchd\n/Applications/inlook.app/Contents/MacOS/inlook-mcp\n/Applications/inlook.app/Contents/MacOS/inlook-mcp'
  check "默认路径：只有 inlook-mcp 不算运行" 1 is_running
  LIST+=$'\n/Applications/inlook.app/Contents/MacOS/inlook'
  check "默认路径：主程序算运行" 0 is_running
  LIST="/Users/a b/build/inlook.app/Contents/MacOS/inlook"
  check "其他目录的副本（路径含空格）算运行" 0 is_running
  LIST="/tmp/inlook-demo.app/Contents/MacOS/inlook"
  check "其他名称的应用不算运行" 1 is_running
  ps() { return 1; }
  check "读不到进程列表时按运行处理" 0 is_running
  exit $FAILED
) || FAILED=1

# 退不掉时，安装流程要在删除旧应用之前停下。构建和所有改动文件的命令都换成替身
GOT=0
/bin/bash -c '
  source scripts/install-app.sh
  scripts/build-app.sh() { echo built; }
  rm() { echo touched; }; ditto() { echo touched; }; open() { echo touched; }
  quit_app() { return 1; }
  main' > "$TMP/main" 2>&1 || GOT=$?
if [ $GOT = 1 ] && [ "$(cat "$TMP/main")" = built ]; then echo "✔ 退出超时后不删除、不覆盖旧应用"; else echo "✘ 退出超时后仍继续安装"; FAILED=1; fi

# 真实进程：路径只匹配本次临时目录
BIN="$TMP/a b/inlook.app/Contents/MacOS"
mkdir -p "$BIN"
printf '#include <unistd.h>\nint main(void){ for(;;) pause(); }\n' | cc -x c - -o "$BIN/inlook"
cp "$BIN/inlook" "$BIN/inlook-mcp"
MAIN_EXE="${BIN#/private}/inlook"
MAIN_PID=""
start() { "$BIN/$1" "${@:2}" & PIDS+=($!); disown; LAST=$!; }
ASKED="$TMP/asked"
QUITS=yes
osascript() { echo asked >> "$ASKED"; [ $QUITS = no ] || kill "$MAIN_PID"; }

for _ in 1 2 3 4; do start inlook-mcp; done
HELPERS=("${PIDS[@]}")
start inlook-mcp "$BIN/inlook" # 参数里带主程序路径
HELPERS+=("$LAST")
sleep 0.3

check "主程序已退出、5 个 inlook-mcp 仍在：可以安装" 0 quit_app
[ ! -e "$ASKED" ] && echo "✔ 未发送多余的退出请求" || { echo "✘ 发送了多余的退出请求"; FAILED=1; }

start inlook; MAIN_PID=$LAST; sleep 0.3
check "检测到主程序在运行" 0 is_running
check "主程序正常退出后可以安装" 0 quit_app
[ -s "$ASKED" ] && echo "✔ 已请求正常退出" || { echo "✘ 没有请求正常退出"; FAILED=1; }

start inlook; MAIN_PID=$LAST; QUITS=no; sleep 0.3
SECONDS=0
check "主程序不退出时停止安装" 1 quit_app
grep -q "未能在 10 秒内退出" "$TMP/out" && [ $SECONDS -ge 10 ] && echo "✔ 等满 10 秒并报错（${SECONDS} 秒）" || { echo "✘ 超时保护不正确（${SECONDS} 秒）"; FAILED=1; }
kill -0 "$MAIN_PID" 2>/dev/null && echo "✔ 没有强制结束主程序" || { echo "✘ 主程序被结束"; FAILED=1; }

ALIVE=0
for pid in "${HELPERS[@]}"; do kill -0 "$pid" 2>/dev/null && ALIVE=$((ALIVE + 1)); done
[ $ALIVE = 5 ] && echo "✔ inlook-mcp 均未受影响" || { echo "✘ 只剩 $ALIVE 个 inlook-mcp"; FAILED=1; }

[ $FAILED = 0 ] && echo "全部通过" || { echo "有失败项" >&2; exit 1; }
