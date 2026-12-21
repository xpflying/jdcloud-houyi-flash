#!/usr/bin/env bash
# 04-ssh-router.sh — SSH/SCP 统一封装(兼容固件自带老dropbear)
# 用法(公钥模式，默认):
#   KEY=.ssh-key ROUTER_IP=192.168.68.1 PORT=2222 04-ssh-router.sh cmd "远程命令"
#   KEY=.ssh-key ROUTER_IP=192.168.68.1 PORT=2222 04-ssh-router.sh get <远程路径> <本地路径>
#   KEY=.ssh-key ROUTER_IP=192.168.68.1 PORT=2222 04-ssh-router.sh put <本地路径> <远程路径>
# 用法(密码 askpass 备选模式，当老 dropbear 拒绝公钥时):
#   printf '#!/bin/sh\necho "<后台密码>"\n' > askpass.sh && chmod +x askpass.sh
#   ASKPASS=$PWD/askpass.sh ROUTER_IP=192.168.68.1 PORT=2222 04-ssh-router.sh cmd "id"
set -u
KEY=${KEY:-.ssh-key}
ASKPASS=${ASKPASS:-}
ROUTER_IP=${ROUTER_IP:-192.168.68.1}
PORT=${PORT:-2222}
USER=${USER_NAME:-root}

usage() {
  echo "usage: [KEY=.ssh-key | ASKPASS=$PWD/askpass.sh] $0 cmd <remote-command> [args...]"
  echo "       [KEY=.ssh-key | ASKPASS=$PWD/askpass.sh] $0 get <remote-path> <local-path>"
  echo "       [KEY=.ssh-key | ASKPASS=$PWD/askpass.sh] $0 put <local-path> <remote-path>"
}

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
          -o HostKeyAlgorithms=ssh-rsa
          -o PubkeyAcceptedAlgorithms=+ssh-rsa
          -o ConnectTimeout=10)

case "${1:-}" in
  cmd) [ $# -ge 2 ] || { usage >&2; exit 2; } ;;
  get|put) [ $# -eq 3 ] || { usage >&2; exit 2; } ;;
  *) usage >&2; exit 2 ;;
esac
case "$PORT" in
  ''|*[!0-9]*) echo "PORT必须是十进制整数" >&2; exit 2 ;;
esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "PORT范围必须是 1 到 65535" >&2
  exit 2
fi

if [ -n "$ASKPASS" ]; then
  if [ ! -x "$ASKPASS" ]; then
    echo "ASKPASS 不存在或不可执行: $ASKPASS" >&2
    exit 2
  fi
  export SSH_ASKPASS="$ASKPASS"
  export SSH_ASKPASS_REQUIRE=force
  export DISPLAY="${DISPLAY:-:0}"
  SSH_OPTS+=(-o PubkeyAuthentication=no -o PreferredAuthentications=password)
else
  if [ ! -r "$KEY" ]; then
    echo "SSH 私钥不存在或不可读: $KEY" >&2
    exit 2
  fi
  SSH_OPTS+=(-i "$KEY")
fi

case "${1:-}" in
  cmd)
    shift
    exec ssh "${SSH_OPTS[@]}" -p "$PORT" "$USER@$ROUTER_IP" "$@"
    ;;
  get)
    shift
    exec scp -O "${SSH_OPTS[@]}" -P "$PORT" "$USER@$ROUTER_IP:$1" "$2"
    ;;
  put)
    shift
    exec scp -O "${SSH_OPTS[@]}" -P "$PORT" "$1" "$USER@$ROUTER_IP:$2"
    ;;
  *) usage >&2; exit 2 ;;
esac
