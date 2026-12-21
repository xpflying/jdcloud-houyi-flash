#!/usr/bin/env bash
# 本地与 CI 共用的脚本和 AI_RUNBOOK 回归检查。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

for script in tools/*.sh; do
  bash -n "$script"
done

python3 - "$TMP" <<'PY'
from pathlib import Path
import re
import subprocess
import sys

root = Path.cwd()
tmp = Path(sys.argv[1])
text = (root / "AI_RUNBOOK.md").read_text()
blocks = re.findall(r"```bash\n(.*?)```", text, re.S)
if len(blocks) != 20:
    raise SystemExit(f"expected 20 bash blocks, got {len(blocks)}")
for index, block in enumerate(blocks, 1):
    path = tmp / f"runbook-{index}.sh"
    path.write_text(block)
    subprocess.run(["bash", "-n", str(path)], check=True)

required = [
    "REMOTE_GPT_MD5=",
    "REMOTE_HEAD_MD5=",
    "UPDATE FAILED",
    "UPDATE IN PROGRESS",
    "router_get /tmp/p0_GPT.img backup/p0_GPT.img",
    "wireless.$RADIO_2G.htmode=",
    "wireless.$RADIO_5G.htmode=",
    "ConnectTimeout=5",
    "SSH6_READY=",
    "BEFORE_BOOT_ID=",
    "CURRENT_BOOT_ID=",
    "FACTORY_LAYOUT=${FACTORY_LAYOUT:-stock}",
    "FD3=/proc/self/fd/3",
    "### 6.0 [USER]",
]
for marker in required:
    if marker not in text:
        raise SystemExit(f"missing runbook marker: {marker}")
prefix = blocks[1].split("# 1.1", 1)[0]
(tmp / "factory-functions.sh").write_text(prefix)
PY

# factory 校验默认检查 stock 魔数，custom 模式必须显式选择。
mkdir -p "$TMP/factory"
cat > "$TMP/factory/test.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
source "$TMP/factory-functions.sh"
cd "$TMP/factory"
python3 -c '
with open("openwrt-factory.bin", "wb") as f:
    f.truncate(7 * 1024 * 1024)
    f.seek(0); f.write(bytes.fromhex("d00dfeed"))
    f.seek(6144 * 1024); f.write(b"hsqs")
'
expected=\$(sha256_file openwrt-factory.bin)
verify_factory "\$expected"
set +e
verify_factory deadbeef pmyy
bad_hash_rc=\$?
set -e
[ "\$bad_hash_rc" -ne 0 ]
python3 -c 'open("openwrt-factory.bin", "wb").truncate(7 * 1024 * 1024)'
expected=\$(sha256_file openwrt-factory.bin)
verify_factory "\$expected" custom
set +e
verify_factory "\$expected" stock
bad_magic_rc=\$?
set -e
[ "\$bad_magic_rc" -ne 0 ]
python3 -c 'open("openwrt-factory.bin", "wb").truncate(67585 * 1024)'
set +e
verify_factory "\$expected" stock
oversize_rc=\$?
set -e
[ "\$oversize_rc" -ne 0 ]
rm -f openwrt-factory.bin
EOF
bash "$TMP/factory/test.sh" >/dev/null

# RPC 会话过期必须统一归类为 access-denied。
mkdir -p "$TMP/bin"
cat > "$TMP/bin/curl" <<'MOCK_CURL'
#!/bin/sh
printf '%s' '{"error":{"message":"Access denied"}}'
MOCK_CURL
chmod +x "$TMP/bin/curl"
set +e
rpc_output=$(PATH="$TMP/bin:$PATH" SESSIONID=test tools/02-inject.sh 'echo test' 2>&1)
rpc_rc=$?
set -e
[ "$rpc_rc" -ne 0 ]
printf '%s' "$rpc_output" | grep -Fq '会话无效'

# 06-pull-part 必须按十进制处理前导零，并拒绝非 512 倍数字节数。
set +e
pull_output=$(tools/06-pull-part.sh 8000 "$TMP/nope" 01000 2>&1)
pull_rc=$?
set -e
[ "$pull_rc" -ne 0 ]
printf '%s' "$pull_output" | grep -Fq '512倍数'

# 06-pull-part 必须在 TCP 分片小于 4096 字节时仍读满目标长度。
python3 - "$TMP/shortread.port" <<'PY' &
import pathlib
import socket
import sys
import time

port_file = pathlib.Path(sys.argv[1])
server = socket.socket()
server.bind(("127.0.0.1", 0))
server.listen(1)
port_file.write_text(str(server.getsockname()[1]))
client, _ = server.accept()
for _ in range(16):
    client.sendall(b"x" * 1024)
    time.sleep(0.01)
client.close()
server.close()
PY
SHORTREAD_PID=$!
for _ in $(seq 1 50); do
  [ -s "$TMP/shortread.port" ] && break
  sleep 0.1
done
shortread_port=$(cat "$TMP/shortread.port")
ROUTER_IP=127.0.0.1 tools/06-pull-part.sh "$shortread_port" "$TMP/shortread.out" 16384 > "$TMP/shortread.log"
wait "$SHORTREAD_PID" || true
shortread_size=$(python3 -c 'import os,sys; print(os.path.getsize(sys.argv[1]))' "$TMP/shortread.out")
[ "$shortread_size" -eq 16384 ]
grep -Fq 'PULL_OK' "$TMP/shortread.log"

# 05-backup-part 必须按十进制处理前导零，且保留精确大小和双侧 MD5 校验。
mkdir -p "$TMP/part/tools" "$TMP/part/backup"
cp tools/05-backup-part.sh "$TMP/part/tools/05-backup-part.sh"
cat > "$TMP/part/tools/04-ssh-router.sh" <<'MOCK_SSH'
#!/usr/bin/env bash
set -u
op=${1:-}
arg=${2:-}
if [ "$op" = cmd ]; then
  case "$arg" in
    'cat /sys/class/block/mmcblk0p11/size') printf '100\n' ;;
    'rm -f /tmp/bk.img') : ;;
    'md5sum /tmp/bk.img')
      if command -v md5sum >/dev/null 2>&1; then md5sum /tmp/bk.img; else md5 -r /tmp/bk.img; fi
      ;;
    dd\ *)
      count=$(printf '%s' "$arg" | sed -n 's/.*count=\([0-9][0-9]*\).*/\1/p')
      count=${count:-100}
      dd if=/dev/zero of=/tmp/bk.img bs=512 count="$count" >/dev/null 2>&1
      ;;
    *) exit 1 ;;
  esac
elif [ "$op" = get ]; then
  cp "$2" "$3"
else
  exit 2
fi
MOCK_SSH
chmod +x "$TMP/part/tools/04-ssh-router.sh"
(cd "$TMP/part" && KEY=test "$TMP/part/tools/05-backup-part.sh" 11 APPSBL 08 010) > "$TMP/backup.out"
grep -Fq '大小=5120' "$TMP/backup.out"

# 大分区必须走真实流式管道分流（通过 /bin/sh 执行真实远端命令串，禁止伪造 stdout）。
mkdir -p "$TMP/stream/tools" "$TMP/stream/backup" "$TMP/md5bin"
if ! command -v md5sum >/dev/null 2>&1; then
  cat > "$TMP/md5bin/md5sum" <<'MD5_WRAP'
#!/bin/sh
md5 -r "$@"
MD5_WRAP
  chmod +x "$TMP/md5bin/md5sum"
fi
python3 -c 'import sys; open(sys.argv[1], "wb").truncate(70000 * 512)' "$TMP/fake_mmcblk0p11"
cp tools/05-backup-part.sh "$TMP/stream/tools/05-backup-part.sh"
cat > "$TMP/stream/tools/04-ssh-router.sh" <<MOCK_STREAM_SSH
#!/usr/bin/env bash
set -u
op=\${1:-}
arg=\${2:-}
if [ "\$op" = cmd ]; then
  case "\$arg" in
    'cat /sys/class/block/mmcblk0p11/size') printf '70000\n' ;;
    *)
      real_cmd="\${arg//\/dev\/mmcblk0p11/$TMP/fake_mmcblk0p11}"
      PATH="\$PATH:$TMP/md5bin" exec /bin/sh -c "\$real_cmd"
      ;;
  esac
else
  exit 1
fi
MOCK_STREAM_SSH
chmod +x "$TMP/stream/tools/04-ssh-router.sh"
(cd "$TMP/stream" && KEY=test "$TMP/stream/tools/05-backup-part.sh" 11 APPSBL) > "$TMP/stream.out"
grep -Fq '流式备份' "$TMP/stream.out"
grep -Fq '大小=35840000' "$TMP/stream.out"
rm -rf "$TMP/stream" "$TMP/fake_mmcblk0p11"

# SSH 私钥缺失时必须输出可读错误，而不是静默退出。
set +e
missing_key_output=$(KEY="$TMP/no-such-key" tools/05-backup-part.sh 11 APPSBL 2>&1)
missing_key_rc=$?
set -e
[ "$missing_key_rc" -ne 0 ]
printf '%s' "$missing_key_output" | grep -Fq '无法读取远端分区扇区数'

# 03-tel-cmd 必须兼容 PTY 输入回显、>300 行快速输出、对端异常 EOF 及非零状态码回传。
start_telnet_mock() {
  local mode=$1 port_file="$TMP/telnet-$1.port"
  python3 - "$port_file" "$mode" <<'PY' &
import pathlib
import re
import socket
import sys
import time

port_file = pathlib.Path(sys.argv[1])
mode = sys.argv[2]
server = socket.socket()
server.bind(("127.0.0.1", 0))
server.listen(1)
port_file.write_text(str(server.getsockname()[1]))
client, _ = server.accept()
client.sendall(b"\xff\xfd\x01\xff\xfb\x01Welcome\r\n")
buffer = b""
closed = False
while not closed:
    data = client.recv(4096)
    if not data:
        break
    buffer += data
    while b"\r\n" in buffer:
        line, buffer = buffer.split(b"\r\n", 1)
        # 模拟真实 PTY 先回显输入命令行，稍作停顿后再输出执行结果
        client.sendall(line + b"\r\n")
        time.sleep(0.03)
        if line == b"root":
            response = b"login\r\n"
        elif line == b"secret":
            response = b"pass\r\n"
        elif not line.startswith(b"printf"):
            if mode == "eof":
                closed = True
                break
            continue
        elif mode == "fail":
            match = re.search(br"RC_(\d+):", line)
            index = match.group(1) if match else b"1"
            response = b"remote failure\r\n__TELCMD_RC_" + index + b":7__\r\n"
        elif mode == "manylines":
            match = re.search(br"RC_(\d+):", line)
            index = match.group(1) if match else b"1"
            bulk = b"".join(f"line-{i}\r\n".encode() for i in range(350))
            response = bulk + b"__TELCMD_RC_" + index + b":0__\r\n"
        else:
            match = re.search(br"RC_(\d+):", line)
            index = match.group(1) if match else b"1"
            response = b"uid=0\r\n__TELCMD_RC_" + index + b":0__\r\n"
        client.sendall(response)
client.close()
server.close()
PY
  TELNET_PID=$!
  for _ in $(seq 1 50); do
    [ -s "$port_file" ] && return 0
    sleep 0.1
  done
  echo 'Telnet mock did not start' >&2
  exit 1
}

start_telnet_mock ok
telnet_port=$(cat "$TMP/telnet-ok.port")
telnet_output=$(HOST=127.0.0.1 PORT="$telnet_port" TPASS=secret tools/03-tel-cmd.sh -u root id 'echo hi &' '# trailing comment' 2>&1)
wait "$TELNET_PID" || true
grep -Fq '=== RC: 0 ===' <<<"$telnet_output"

start_telnet_mock manylines
telnet_port=$(cat "$TMP/telnet-manylines.port")
telnet_output=$(HOST=127.0.0.1 PORT="$telnet_port" TPASS=secret tools/03-tel-cmd.sh -u root dmesg 2>&1)
wait "$TELNET_PID" || true
grep -Fq 'line-349' <<<"$telnet_output"
grep -Fq '=== RC: 0 ===' <<<"$telnet_output"

start_telnet_mock eof
telnet_port=$(cat "$TMP/telnet-eof.port")
set +e
telnet_output=$(HOST=127.0.0.1 PORT="$telnet_port" TPASS=secret tools/03-tel-cmd.sh -u root 'exit' 2>&1)
telnet_eof_rc=$?
set -e
wait "$TELNET_PID" || true
[ "$telnet_eof_rc" -ne 0 ]
grep -Fq 'TELNET_EOF' <<<"$telnet_output"

start_telnet_mock fail
telnet_port=$(cat "$TMP/telnet-fail.port")
set +e
telnet_output=$(HOST=127.0.0.1 PORT="$telnet_port" TPASS=secret tools/03-tel-cmd.sh -u root false 2>&1)
telnet_rc=$?
set -e
wait "$TELNET_PID" || true
[ "$telnet_rc" -ne 0 ]
grep -Fq '=== RC: 7 ===' <<<"$telnet_output"

echo 'all checks passed'
