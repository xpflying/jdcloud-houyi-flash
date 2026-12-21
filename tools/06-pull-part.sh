#!/usr/bin/env bash
# 06-pull-part.sh — 从路由器拉取指定字节数(路由器侧 nc 推送,PC 侧 /dev/tcp 拉取)
# 用法: pull-part.sh <port> <outfile> <bytes>
# 说明: 仅在路由器侧有可监听的 nc 时可用;固件自带 busybox nc 不支持 -l,
#       推荐改用 04-ssh-router.sh get(scp),此脚本留作通用方案。
set -euo pipefail
umask 077
ROUTER_IP=${ROUTER_IP:-192.168.68.1}
PORT=${1:?port} OUT=${2:?outfile} BYTES=${3:?bytes}
case "$PORT" in
  ''|*[!0-9]*) echo "PORT必须是十进制整数" >&2; exit 2 ;;
esac
PORT=$((10#$PORT))
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "PORT范围必须是 1 到 65535" >&2
  exit 2
fi
case "$BYTES" in
  ''|*[!0-9]*) echo "BYTES必须是十进制整数" >&2; exit 2 ;;
esac
BYTES=$((10#$BYTES))
[ "$BYTES" -gt 0 ] || { echo "BYTES必须大于 0" >&2; exit 2; }
[ $((BYTES % 512)) -ne 0 ] && { echo "BYTES必须是512倍数" >&2; exit 2; }
if [ $((BYTES % 4096)) -eq 0 ]; then BS=4096; else BS=512; fi
CNT=$((BYTES / BS))

file_size() {
  stat -c %s "$1" 2>/dev/null || stat -f %z "$1" 2>/dev/null || echo 0
}
local_md5() {
  if command -v md5sum >/dev/null 2>&1; then
    md5sum "$1"
  else
    md5 -r "$1"
  fi
}

echo "拉取 $OUT : $BYTES 字节 (精确字节流)"
if command -v timeout >/dev/null 2>&1; then
  PORT="$PORT" OUT="$OUT" BYTES="$BYTES" ROUTER_IP="$ROUTER_IP" timeout 180 bash -c '
    exec 3<>/dev/tcp/$ROUTER_IP/$PORT || { echo CONNECT_FAIL; exit 1; }
    head -c "$BYTES" <&3 > "$OUT"
  ' || { echo "PULL超时或失败"; exit 1; }
elif command -v gtimeout >/dev/null 2>&1; then
  PORT="$PORT" OUT="$OUT" BYTES="$BYTES" ROUTER_IP="$ROUTER_IP" gtimeout 180 bash -c '
    exec 3<>/dev/tcp/$ROUTER_IP/$PORT || { echo CONNECT_FAIL; exit 1; }
    head -c "$BYTES" <&3 > "$OUT"
  ' || { echo "PULL超时或失败"; exit 1; }
elif command -v python3 >/dev/null 2>&1; then
  PORT="$PORT" OUT="$OUT" BYTES="$BYTES" ROUTER_IP="$ROUTER_IP" python3 - <<'PY' || { echo "PULL超时或失败"; exit 1; }
import os
import socket
import time

host = os.environ["ROUTER_IP"]
port = int(os.environ["PORT"])
target = int(os.environ["BYTES"])
deadline = time.monotonic() + 180
received = 0
with socket.create_connection((host, port), timeout=10) as sock, open(os.environ["OUT"], "wb") as output:
    sock.settimeout(10)
    while received < target:
        if time.monotonic() >= deadline:
            raise SystemExit("PULL timeout")
        chunk = sock.recv(min(65536, target - received))
        if not chunk:
            raise SystemExit("PULL connection closed before target size")
        output.write(chunk)
        received += len(chunk)
PY
else
  echo "缺少 timeout/gtimeout/python3，请安装 GNU coreutils 或改用 04-ssh-router.sh 的 scp" >&2
  exit 2
fi
actual=$(file_size "$OUT")
if [ "$actual" -eq "$BYTES" ]; then
  echo "PULL_OK $OUT ($actual 字节)"
  local_md5 "$OUT"
else
  echo "PULL_SIZE_MISMATCH 期望=$BYTES 实际=$actual"
  exit 1
fi
