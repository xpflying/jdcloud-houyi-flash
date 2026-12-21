#!/usr/bin/env bash
# 05-backup-part.sh <pN> <名称> [SKIP扇区] [COUNT扇区] — 备份分区到PC并双侧MD5与精确大小校验
# 示例:
#   tools/05-backup-part.sh 11 APPSBL
#   tools/05-backup-part.sh 23 plugin_head 0 4096
# 依赖: 04-ssh-router.sh(先设 KEY/ROUTER_IP/PORT 环境变量)
set -euo pipefail
umask 077
CALL_PWD=$PWD
[ -n "${KEY:-}" ] && [ "${KEY#/}" = "$KEY" ] && KEY="$CALL_PWD/$KEY"
[ -n "${ASKPASS:-}" ] && [ "${ASKPASS#/}" = "$ASKPASS" ] && ASKPASS="$CALL_PWD/$ASKPASS"
cd "$(dirname "$0")"
[ $# -lt 2 ] && { echo "usage: $0 <分区编号> <名称> [SKIP扇区] [COUNT扇区]"; exit 2; }
PN=$1 NAME=$2 SKIP=${3:-0} CNT=${4:-}
case "$PN" in
  ''|*[!0-9]*)
    echo "❌ 分区编号必须为纯数字，收到: [$PN]（请勿把编号与名称包在同一个引号里）" >&2
    exit 2
    ;;
esac
PN=$((10#$PN))
if [ "$PN" -lt 1 ] || [ "$PN" -gt 26 ]; then
  echo "❌ 分区编号必须在 1 到 26 之间，收到: [$PN]" >&2
  exit 2
fi
case "$NAME" in
  ''|*[!A-Za-z0-9_.-]*)
    echo "❌ 分区名称只能包含字母、数字、点、下划线和短横线" >&2
    exit 2
    ;;
esac
case "$SKIP" in
  ''|*[!0-9]*)
    echo "❌ SKIP 必须是非负十进制整数，收到: [$SKIP]" >&2
    exit 2
    ;;
esac
SKIP=$((10#$SKIP))
if [ -n "$CNT" ]; then
  case "$CNT" in
    ''|*[!0-9]*)
      echo "❌ COUNT 必须是非负十进制整数，收到: [$CNT]" >&2
      exit 2
      ;;
  esac
  CNT=$((10#$CNT))
  if [ "$CNT" -eq 0 ]; then
    echo "❌ COUNT 必须大于 0" >&2
    exit 2
  fi
fi

KEY=${KEY:-../.ssh-key}
ASKPASS=${ASKPASS:-}
ROUTER_IP=${ROUTER_IP:-192.168.68.1}
PORT=${PORT:-2222}
OUT="../backup/p${PN}_${NAME}.img"
mkdir -p ../backup

file_size() {
  stat -c %s "$1" 2>/dev/null || stat -f %z "$1" 2>/dev/null || echo 0
}
local_md5() {
  if command -v md5sum >/dev/null 2>&1; then
    md5sum "$1" 2>/dev/null | awk '{print $1}'
  else
    md5 -r "$1" 2>/dev/null | awk '{print $1}'
  fi
}

check_local_backup() {
  if ! LMD5=$(local_md5 "$OUT"); then
    echo "p$PN $NAME ❌ 本地 MD5 计算失败" >&2
    return 1
  fi
  SZ=$(file_size "$OUT")
  if [[ ! "$LMD5" =~ ^[0-9a-fA-F]{32}$ ]]; then
    echo "p$PN $NAME ❌ 本地 MD5 无效: [$LMD5]" >&2
    return 1
  fi
  if [ "$RMD5" = "$LMD5" ] && [ "$SZ" -eq "$EXPECTED_BYTES" ]; then
    echo "p$PN $NAME OK md5=$LMD5 大小=$SZ"
    return 0
  fi
  echo "p$PN $NAME ❌ MD5不一致或文件大小错误 远程=[$RMD5] 本地=[$LMD5] 大小=$SZ 期望=$EXPECTED_BYTES" >&2
  return 1
}

R=/tmp/bk.img
STREAM_THRESHOLD_SECTORS=65536
USED_REMOTE_TMP=0
STREAM_ERR=""
cleanup() {
  [ -n "${STREAM_ERR:-}" ] && rm -f "$STREAM_ERR"
  if [ "$USED_REMOTE_TMP" -eq 1 ]; then
    KEY="$KEY" ASKPASS="$ASKPASS" ROUTER_IP="$ROUTER_IP" PORT="$PORT" ./04-ssh-router.sh cmd "rm -f $R" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

if ! PART_QUERY_OUTPUT=$(KEY="$KEY" ASKPASS="$ASKPASS" ROUTER_IP="$ROUTER_IP" PORT="$PORT" ./04-ssh-router.sh cmd "cat /sys/class/block/mmcblk0p$PN/size" 2>&1); then
  echo "p$PN $NAME ❌ 无法读取远端分区扇区数: $PART_QUERY_OUTPUT" >&2
  exit 1
fi
PART_SECTORS=$(printf '%s\n' "$PART_QUERY_OUTPUT" | tr -d '\r' | tail -n 1)
case "$PART_SECTORS" in
  ''|*[!0-9]*)
    echo "p$PN $NAME ❌ 无法读取远端分区扇区数" >&2
    exit 1
    ;;
esac
if [ "$SKIP" -ge "$PART_SECTORS" ]; then
  echo "❌ SKIP 超过分区范围，分区扇区数=$PART_SECTORS" >&2
  exit 2
fi
if [ -n "$CNT" ] && [ "$CNT" -gt "$((PART_SECTORS - SKIP))" ]; then
  echo "❌ COUNT 超过分区剩余范围，分区剩余扇区数=$((PART_SECTORS - SKIP))" >&2
  exit 2
fi

if [ -n "$CNT" ]; then
  EXPECTED_SECTORS=$CNT
else
  EXPECTED_SECTORS=$((PART_SECTORS - SKIP))
fi
EXPECTED_BYTES=$((EXPECTED_SECTORS * 512))

if [ "$SKIP" -eq 0 ] && [ -z "$CNT" ] && [ $((PART_SECTORS % 8)) -eq 0 ]; then
  DDCMD="dd if=/dev/mmcblk0p$PN of=$R bs=4096"
else
  DDCMD="dd if=/dev/mmcblk0p$PN of=$R bs=512 skip=$SKIP ${CNT:+count=$CNT}"
fi

if [ "$SKIP" -eq 0 ] && [ -z "$CNT" ] && [ "$EXPECTED_SECTORS" -gt "$STREAM_THRESHOLD_SECTORS" ]; then
  echo "--- p$PN ($NAME), 流式备份 ---"
  STREAM_BS=512
  [ $((PART_SECTORS % 8)) -eq 0 ] && STREAM_BS=4096
  STREAM_CMD="FD3=/proc/self/fd/3; [ -e \"\$FD3\" ] || FD3=/dev/fd/3; { dd if=/dev/mmcblk0p$PN bs=$STREAM_BS 2>/dev/null | { tee \"\$FD3\" | md5sum >&2; } 3>&1; }"
  STREAM_ERR=$(mktemp)
  if ! KEY="$KEY" ASKPASS="$ASKPASS" ROUTER_IP="$ROUTER_IP" PORT="$PORT" \
      ./04-ssh-router.sh cmd "$STREAM_CMD" \
      > "$OUT" 2> "$STREAM_ERR"; then
    STREAM_OUTPUT=$(cat "$STREAM_ERR" 2>/dev/null || true)
    rm -f "$STREAM_ERR"
    STREAM_ERR=""
    echo "p$PN $NAME ❌ 流式备份失败: $STREAM_OUTPUT" >&2
    exit 1
  fi
  RMD5_OUTPUT=$(cat "$STREAM_ERR" 2>/dev/null || true)
  rm -f "$STREAM_ERR"
  STREAM_ERR=""
  RMD5=$(printf '%s\n' "$RMD5_OUTPUT" | awk 'length($1) == 32 {print $1}' | tail -n 1)
  if [[ ! "$RMD5" =~ ^[0-9a-fA-F]{32}$ ]]; then
    echo "p$PN $NAME ❌ 流式备份远端 MD5 无效: [$RMD5] 远端输出=[$RMD5_OUTPUT]" >&2
    exit 1
  fi
  check_local_backup
  exit $?
fi

echo "--- p$PN ($NAME) ---"
USED_REMOTE_TMP=1
sleep 1
if ! DD_OUTPUT=$(KEY="$KEY" ASKPASS="$ASKPASS" ROUTER_IP="$ROUTER_IP" PORT="$PORT" ./04-ssh-router.sh cmd "$DDCMD" 2>&1); then
  echo "p$PN $NAME ❌ 远端 dd 读取失败: $DD_OUTPUT" >&2
  exit 1
fi
sleep 1.5
if ! RMD5_OUTPUT=$(KEY="$KEY" ASKPASS="$ASKPASS" ROUTER_IP="$ROUTER_IP" PORT="$PORT" ./04-ssh-router.sh cmd "md5sum $R" 2>&1); then
  RMD5_OUTPUT=""
fi
RMD5=$(printf '%s\n' "$RMD5_OUTPUT" | awk '{print $1}' | tail -n 1)
if [ -z "$RMD5" ]; then
  sleep 3
  if ! RMD5_OUTPUT=$(KEY="$KEY" ASKPASS="$ASKPASS" ROUTER_IP="$ROUTER_IP" PORT="$PORT" ./04-ssh-router.sh cmd "md5sum $R" 2>&1); then
    RMD5_OUTPUT=""
  fi
  RMD5=$(printf '%s\n' "$RMD5_OUTPUT" | awk '{print $1}' | tail -n 1)
fi
if [[ ! "$RMD5" =~ ^[0-9a-fA-F]{32}$ ]]; then
  echo "p$PN $NAME ❌ 远端 MD5 无效: [$RMD5] 远端输出=[$RMD5_OUTPUT]" >&2
  exit 1
fi
sleep 1.5
if ! SCP_OUTPUT=$(KEY="$KEY" ASKPASS="$ASKPASS" ROUTER_IP="$ROUTER_IP" PORT="$PORT" ./04-ssh-router.sh get "$R" "$OUT" 2>&1); then
  echo "p$PN $NAME ❌ scp 拉取失败: $SCP_OUTPUT" >&2
  exit 1
fi
sleep 1
check_local_backup
