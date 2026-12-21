#!/usr/bin/env bash
# tel-cmd.sh — /dev/tcp 版 telnet 命令执行器
# 用法: tel-cmd.sh [-H host] [-p port] [-u user] [-P pass] cmd1 [cmd2 ...]
set -u -o pipefail
HOST=${HOST:-192.168.68.1} PORT=${PORT:-23} TUSER=${TUSER:-} TPASS=${TPASS:-}
TELNET_COMMAND_TIMEOUT=${TELNET_COMMAND_TIMEOUT:-300}
while getopts ":H:p:u:P:" o 2>/dev/null; do
  case "$o" in
    H) HOST=$OPTARG ;; p) PORT=$OPTARG ;;
    u) TUSER=$OPTARG ;; P) TPASS=$OPTARG ;;
    :) echo "选项 -$OPTARG 缺少参数" >&2; exit 2 ;;
    \?) echo "未知选项: -$OPTARG" >&2; exit 2 ;;
  esac
done
shift $((OPTIND-1))
[ $# -lt 1 ] && { echo "usage: $0 [-u user] [-P pass] cmd..."; exit 2; }
case "$PORT" in
  ''|*[!0-9]*) echo "PORT必须是十进制整数" >&2; exit 2 ;;
esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "PORT范围必须是 1 到 65535" >&2
  exit 2
fi
case "$TELNET_COMMAND_TIMEOUT" in
  ''|*[!0-9]*) echo 'TELNET_COMMAND_TIMEOUT必须是十进制整数' >&2; exit 2 ;;
esac
[ "$TELNET_COMMAND_TIMEOUT" -gt 0 ] || { echo 'TELNET_COMMAND_TIMEOUT必须大于 0' >&2; exit 2; }

# 连接失败必须给出提示，并且文件描述符必须在当前 shell 中保持打开。
if ! { exec 3<>"/dev/tcp/$HOST/$PORT"; } 2>/dev/null; then
  echo "CONNECT_FAIL: $HOST:$PORT 连不上(telnetd未开启或网络不通)"
  exit 1
fi
echo "CONNECTED $HOST:$PORT"

send_line() {
  printf '%s\r\n' "$1" >&3
}

# 读输出直到见到命令结束标记（或无标记时连续2次1秒无新数据），过滤 telnet 协商控制字节并按真实墙钟秒数判超时。
drain() {
  local marker=${1:-} chunk="" clean="" idle=0 output="" read_rc=0
  local deadline=$((SECONDS + TELNET_COMMAND_TIMEOUT)) eof_sec=-1 eof_hits=0 now=0
  while :; do
    chunk=""
    if IFS= read -t 1 -r -n 4096 chunk <&3; then
      read_rc=0
    else
      read_rc=$?
    fi
    if [ -n "$chunk" ] || [ "$read_rc" -eq 0 ]; then
      if [ -n "$chunk" ]; then
        if ! clean=$(LC_ALL=C printf '%s' "$chunk" | LC_ALL=C tr -d '\000-\010\013-\037\177-\377'); then
          echo 'TELNET_FILTER_FAIL: 无法清理协商字节' >&2
          return 1
        fi
      else
        clean=""
      fi
      if [ "$read_rc" -eq 0 ] && [ "${#chunk}" -lt 4096 ]; then
        clean+=$'\n'
      fi
      printf '%s' "$clean"
      output+=$clean
      idle=0
      eof_hits=0
      if [ -n "$marker" ] && [[ "$output" =~ ${marker}[0-9]+__ ]]; then
        break
      fi
    else
      now=$SECONDS
      if [ "$read_rc" -le 128 ]; then
        if [ "$now" -eq "$eof_sec" ]; then
          eof_hits=$((eof_hits + 1))
        else
          eof_sec=$now
          eof_hits=1
        fi
        if [ "$eof_hits" -ge 5 ]; then
          if [ -n "$marker" ]; then
            echo "TELNET_EOF: 远端连接在等待 $marker 时断开" >&2
            return 1
          fi
          break
        fi
      fi
      idle=$((idle + 1))
    fi
    if [ -n "$marker" ]; then
      if [ "$SECONDS" -ge "$deadline" ]; then
        echo "TELNET_MARKER_TIMEOUT: $marker" >&2
        return 1
      fi
    elif [ "$idle" -ge 2 ]; then
      break
    fi
  done
  echo ""
  DRAIN_OUTPUT=$output
}

echo "=== BANNER ==="
drain || exit 1
if [ -n "$TUSER" ]; then
  send_line "$TUSER" || exit 1
  sleep 0.8
  echo "=== LOGIN ==="
  drain || exit 1
fi
if [ -n "$TPASS" ]; then
  send_line "$TPASS" || exit 1
  sleep 0.8
  echo "=== PASS ==="
  drain || exit 1
fi
command_failed=0
command_index=0
for cmd in "$@"; do
  command_index=$((command_index + 1))
  marker="__TELCMD_RC_${command_index}:"
  send_line "$cmd" || exit 1
  status_cmd="printf '__TELCMD_'\"RC_${command_index}:%s__\\n\" \"\$?\""
  send_line "$status_cmd" || exit 1
  echo "=== CMD: $cmd ==="
  drain "$marker" || exit 1
  if [[ "$DRAIN_OUTPUT" =~ ${marker}([0-9]+)__ ]]; then
    cmd_rc=${BASH_REMATCH[1]}
    echo "=== RC: $cmd_rc ==="
    if [ "$cmd_rc" -ne 0 ]; then
      command_failed=1
      break
    fi
  else
    echo "REMOTE_RC_MISSING: $cmd" >&2
    command_failed=1
    break
  fi
done
exec 3<&- 3>&-
exit "$command_failed"
