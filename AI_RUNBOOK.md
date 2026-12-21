# 京东云后羿 RE-CS-03 免拆刷 OpenWrt — AI 执行手册（原厂分区方案）

> 本手册专为 AI 代理（如 Claude Code / Antigravity / 其他 CLI Agent）编写，采用**保持原厂 eMMC 双槽分区表**路线（不改 GPT、不清 `BOOTCONFIG`、只刷双槽 U-Boot），适合纯主路由 / 纯无线 AP 场景，原生兼容 `sysupgrade.bin` 在线升级。

## 给人类的使用说明

```
请阅读 AI_RUNBOOK.md，按照手册帮我把局域网里的京东云后羿路由器按原厂分区方案刷成 OpenWrt。
我的路由器管理密码是 ______。（可选，Phase 2 才需要）
我的本地 factory.bin 路径是 ______。（可选，不提供则按 Phase 1 从社区下载 NSS 版）
```

就这么多。AI 会按 Phase 顺序执行，在需要你动手的地方（按 JOY 键、确认不可逆写入）会停下来问你。

如果手工复制代码块到交互式终端，建议先放入独立子 Shell 执行，例如 `( ... )`，避免 `set -euo pipefail` 在输入错误时影响当前终端。

---

## 机器须知（执行原则，最高优先级）

1. **严格按 Phase 顺序执行**，每个 Phase 的「验证门」未通过禁止进入下一 Phase
2. **任何 MD5/SHA256 校验或分区表断言不匹配 = 立即中止**，不得继续
3. **Phase 4（dd 写入 `p11`/`p12`）和 Phase 5（上传 factory）都是破坏性操作**，执行前必须向用户展示全部命令与校验计划，获得明确肯定回复（如"继续"）才可执行。Phase 6 的 `firstboot -y` 会清空配置，也必须单独确认
4. **严禁修改 GPT、严禁清零 `BOOTCONFIG`、严禁触碰 `p13 ART`、严禁在原厂分区表下格式化 `p16`/`p17` 或运行 `fdisk` 新建 `p18`**
5. 标注 `[USER]` 的动作是物理动作或需要人类决策，必须停下来等用户完成
6. 所有 SSH 密码交互使用 askpass 机制（见 Phase 6.1），不要尝试交互式输入
7. 原厂备份（Phase 3）是强制的，未完成备份不得进入 Phase 4
8. 环境假设：用户 PC（macOS / Linux，建议 GNU bash 4+；或 Windows + Git Bash）与路由器网线直连；原厂路由器默认网段 `192.168.68.0/24`

## 关键参数速查

| 项目 | 值 |
|---|---|
| 设备型号 | 京东云无线宝 AX3000 后羿 `RE-CS-03`（IPQ5018 / 512MB / 原厂 26 分区 eMMC） |
| 适用固件版本 | 已验证 `4.3.1.r4318` / `4.5.3.r4532` / `4.5.3.r4546`。更高版本未验证时停止注入 |
| 原厂路由器 LAN IP | `192.168.68.1`（默认） |
| U-Boot 恢复界面 | **`http://192.168.1.1/`**（监听 **WAN 口**，PC 设静态 `192.168.1.2/24`，页脚 `uboot2.0 version:25.02.06`） |
| U-Boot 恢复入口 | 拔电 → 按住机身 **JOY 实体键** → 插电 → LED 闪烁结束后松手 `[USER]` |
| `uboot.mbn` 原始校验 | 543,506 字节，SHA-256 `8097946c587389c4b1c80d9f1779f3c454136188ca598b2cf8052c799d3ac996`（MD5 `24bd5563f3b812b60286e62d95001d89`） |
| `uboot-640k.bin` 校验 | 655,360 字节（640 KiB 补零），SHA-256 `61d6aba6522356cf8a51b0ddbf5236eb482902626e3bfa157bec4cf1bcefa53b`（MD5 `abc37bfb1ab8889e092f905d1c5524af`） |
| dd 写入参数 | `bs=512 count=1280`（= 640 KiB，与 `0:APPSBL`/`0:APPSBL_1` 分区精确等大） |

## 免责声明与致谢

- 仅限刷**自己拥有**的设备；刷机将终止原厂服务、失去保修、有变砖风险（风险自负）
- 原厂分区免拆路线参考 [DeperTan/houyi-re-cs-03-openwrt](https://github.com/DeperTan/houyi-re-cs-03-openwrt)，双槽不死 U-Boot 与社区构建参考 [pmyy-wt/jdc_re-cs-03](https://github.com/pmyy-wt/jdc_re-cs-03)，NSS 上游参考 [kuncy7/openwrt-nss-edma](https://github.com/kuncy7/openwrt-nss-edma)
- 失败最坏情况：本手册 Phase 3 备份 + TTL 串口（`jdqca`）可救回

---

## Phase 0 — 前置检查

```bash
# 前置检查失败时立即停止，避免在网络或工具链不完整时继续刷机。
set -euo pipefail

# 0.1 确认 PC 与路由器连通（路由器必须 LAN 口直连 PC）
# macOS:              ping -c 2 -W 1500 192.168.68.1
# Linux:              ping -c 2 -W 2 192.168.68.1
# Windows Git Bash:   ping -n 2 -w 1500 192.168.68.1
curl --fail --silent --show-error -m 8 http://192.168.68.1/ | grep -o "京东路由" || {
  echo '未检测到 192.168.68.1 原厂后台' >&2
  exit 1
}   # 应有输出

# 0.2 确认工具链
#     必需：bash、curl、ssh、scp、ssh-keygen、python3
#     摘要命令优先使用 sha256sum/md5sum。macOS 可使用 shasum -a 256/md5 -r 作为回退。
for tool in bash curl ssh scp ssh-keygen; do
  command -v "$tool" >/dev/null 2>&1 || { echo "缺少工具: $tool" >&2; exit 2; }
done
if ! command -v python3 >/dev/null 2>&1; then
  echo '缺少 python3，无法安全编码 JSON、解析响应和选择固件 release' >&2
  exit 2
fi
if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
  echo '缺少 sha256sum 或 shasum' >&2
  exit 2
fi
if ! command -v md5sum >/dev/null 2>&1 && ! command -v md5 >/dev/null 2>&1; then
  echo '缺少 md5sum 或 md5' >&2
  exit 2
fi

# 0.3 建立工作目录（保留本仓库 tools/ 目录）
mkdir -p backup
umask 077
```

**验证门 P0**：ping 通 + curl 有"京东路由"字样。

`[USER]` 确认：① 路由器底标型号为 `RE-CS-03` 且为**原厂 eMMC 分区表**（未刷过大分区 GPT）；② 固件版本属于已验证范围，或已明确停止注入；③ 已断开路由器外网网线并关闭自动升级。

## Phase 1 — 文件准备与校验

```bash
# 本段命令按失败即停执行，避免校验失败后继续刷写。
set -euo pipefail

# 1.0 在当前 shell 定义跨平台摘要函数
sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}
md5_file() {
  if command -v md5sum >/dev/null 2>&1; then
    md5sum "$1" | awk '{print $1}'
  else
    md5 -r "$1" | awk '{print $1}'
  fi
}
verify_factory() {
  local expected="$1" layout="${2:-stock}" max_bytes
  test -n "$expected" || { echo 'factory SHA-256 不能为空' >&2; return 1; }
  test -s openwrt-factory.bin || { echo 'factory 文件不存在或为空' >&2; return 1; }
  max_bytes=$((67584 * 1024))
  test "$(wc -c < openwrt-factory.bin)" -le "$max_bytes" || { echo 'factory 文件超过 67584 KiB' >&2; return 1; }
  test "$(sha256_file openwrt-factory.bin)" = "$expected" || { echo 'factory SHA-256 不匹配' >&2; return 1; }
  case "$layout" in
    stock|pmyy)
      python3 - <<'PY'
from pathlib import Path
p = Path("openwrt-factory.bin")
with p.open("rb") as f:
    if f.read(4) != bytes.fromhex("d00dfeed"):
        raise SystemExit("factory 缺少 FIT/DTB 魔数")
    f.seek(6144 * 1024)
    if f.read(4) != b"hsqs":
        raise SystemExit("factory 未在 6 MiB 偏移处发现 SquashFS 魔数")
PY
      ;;
    custom)
      echo 'factory 使用 custom 布局，仅执行大小和 SHA-256 校验' >&2
      ;;
    *)
      echo "不支持的 factory 布局: $layout（可选 stock、pmyy 或 custom）" >&2
      return 1
      ;;
  esac
}

# 默认校验所有原厂双槽 stock 布局。自定义镜像必须先人工核对分区布局，再显式设为 custom。
FACTORY_LAYOUT=${FACTORY_LAYOUT:-stock}

# 1.1 下载 pmyy-wt 双槽不死 U-Boot 并补零至精确 640 KiB（不下载改版 GPT）
curl --fail --retry 3 --location --output uboot.mbn \
  "https://raw.githubusercontent.com/pmyy-wt/jdc_re-cs-03/37753b786ba019e52815557971160b54b97e8f0b/uboot.mbn"
test -s uboot.mbn
test "$(wc -c < uboot.mbn)" -eq 543506
test "$(sha256_file uboot.mbn)" = 8097946c587389c4b1c80d9f1779f3c454136188ca598b2cf8052c799d3ac996
dd if=/dev/zero of=uboot-640k.bin bs=512 count=1280
dd if=uboot.mbn of=uboot-640k.bin bs=512 conv=notrunc
test "$(wc -c < uboot-640k.bin)" -eq 655360
test "$(sha256_file uboot-640k.bin)" = 61d6aba6522356cf8a51b0ddbf5236eb482902626e3bfa157bec4cf1bcefa53b

# 1.2 准备 OpenWrt factory 固件（二选一）：
# 方式 A（推荐）：使用你自己编译或本地准备的 factory.bin（主路由版或 AP 版）
#   cp /path/to/openwrt-qualcommax-ipq50xx-jdcloud_re-cs-03*-squashfs-factory.bin openwrt-factory.bin
#   EXPECTED_SHA256='<从同一归档 sha256sums 复制 factory 文件的 SHA-256>'
#   verify_factory "$EXPECTED_SHA256" "$FACTORY_LAYOUT"
#
# 方式 B：从 pmyy-wt/jdc_re-cs-03 在线下载 NSS 版 Release
#     通过 API 选择名称中含 nss 的 Release，并固定选择明确的 factory.bin 和 sha256sums 资产。
NSS_JSON=$(curl --fail --retry 3 --location -m 30 \
  "https://api.github.com/repos/pmyy-wt/jdc_re-cs-03/releases?per_page=10")
NSS_ASSETS=$(printf '%s' "$NSS_JSON" | python3 -c 'import json,sys; rs=json.load(sys.stdin); found=None
for r in rs:
    title=(r.get("tag_name","")+r.get("name","")).lower()
    if "nss" not in title: continue
    assets=r.get("assets",[])
    factory=next((a.get("browser_download_url") for a in assets if a.get("name","").endswith("squashfs-factory.bin")), None)
    sums=next((a.get("browser_download_url") for a in assets if a.get("name")=="sha256sums"), None)
    if factory and sums:
        found=(factory,sums); break
if not found: raise SystemExit("没有找到同时包含 factory.bin 和 sha256sums 的 NSS release")
print(found[0]); print(found[1])')
FACTORY_URL=$(printf '%s\n' "$NSS_ASSETS" | sed -n '1p')
SUMS_URL=$(printf '%s\n' "$NSS_ASSETS" | sed -n '2p')
test -n "$FACTORY_URL" && test -n "$SUMS_URL"
FACTORY_ASSET=${FACTORY_URL##*/}
curl --fail --retry 3 --location --output openwrt-factory.bin "$FACTORY_URL"
curl --fail --retry 3 --location --output sha256sums "$SUMS_URL"
EXPECTED_SHA256=$(awk -v name="$FACTORY_ASSET" '$2 == "*" name || $2 == name {print $1; exit}' sha256sums)
verify_factory "$EXPECTED_SHA256" "$FACTORY_LAYOUT"
```

**验证门 P1**：U-Boot 两个文件的大小和 SHA-256 精确通过，factory 文件存在、大小不超过 67,584 KiB，且摘要与同一 release 的 `sha256sums` 精确一致。任一检查失败立即中止。

## Phase 2 — 免拆获取 Root

> 注入原理:后台 API `set_port_forward` 的 `src-dport` 字段命令注入。
> 限制:注入命令中**不得含分号 `;`、`>>`、管道**——会被前置校验拒绝(返回 status:4)。单条简单命令可过。
> 成功标志:JSON-RPC 响应 `"status":1`(status:4=被拒或未生效)。

```bash
# 本段在登录验证通过后才会落盘 .admin-password 供后续 Telnet 子进程复用，完成公钥安装后再清除。
set -euo pipefail
umask 077

# 2.1 获取会话 ID
#     方式 A：API 直接登录。密码通过隐藏输入读取，不写入命令行和 shell 历史。
ADMIN_PASSWORD_FILE="$PWD/.admin-password"
if [ -z "${ADMIN_PASSWORD:-}" ] && [ -r "$ADMIN_PASSWORD_FILE" ]; then
  ADMIN_PASSWORD=$(cat "$ADMIN_PASSWORD_FILE")
fi
if [ -z "${ADMIN_PASSWORD:-}" ]; then
  [ -t 0 ] || { echo '当前为非交互输入，请先设置 ADMIN_PASSWORD 环境变量' >&2; exit 1; }
  read -r -s -p '输入原厂管理密码: ' ADMIN_PASSWORD || { echo '读取原厂管理密码失败' >&2; exit 1; }
  echo
fi
if command -v python3 >/dev/null 2>&1; then
  LOGIN_JSON=$(ADMIN_PASSWORD="$ADMIN_PASSWORD" python3 - <<'PY'
import json
import os
print(json.dumps({"jsonrpc":"2.0","id":1,"method":"call","params":["00000000000000000000000000000000","session","login",{"username":"root","password":os.environ["ADMIN_PASSWORD"],"timeout":600}]}))
PY
  )
else
  LOGIN_JSON=$(jq -n --arg password "$ADMIN_PASSWORD" '{jsonrpc:"2.0",id:1,method:"call",params:["00000000000000000000000000000000","session","login",{username:"root",password:$password,timeout:600}]}')
fi
LOGIN_RESPONSE=$(curl --fail --silent --show-error -m 10 http://192.168.68.1/jdcapi \
  -H 'Content-Type: application/json' --data-binary "$LOGIN_JSON")
unset LOGIN_JSON
if command -v python3 >/dev/null 2>&1; then
  SESSIONID=$(printf '%s' "$LOGIN_RESPONSE" | python3 -c 'import json,sys; d=json.load(sys.stdin); r=d.get("result"); print(r[1].get("ubus_rpc_session", "") if isinstance(r,list) and len(r)>1 and isinstance(r[1],dict) else "")')
else
  SESSIONID=$(printf '%s' "$LOGIN_RESPONSE" | jq -r '.result[1].ubus_rpc_session // empty')
fi
if [ -z "$SESSIONID" ]; then
  rm -f "$ADMIN_PASSWORD_FILE"
  echo '登录失败，未取得 ubus_rpc_session（已清除缓存密码，请核对密码后重试）' >&2
  exit 1
fi
printf '%s\n' "$ADMIN_PASSWORD" > "$ADMIN_PASSWORD_FILE"
chmod 600 "$ADMIN_PASSWORD_FILE"

#     方式 B：浏览器登录 http://192.168.68.1 后，在 Console 执行 document.cookie，
#     只提取 ubus_rpc_session 的值，不要把完整 cookie 发给外部工具。

# 2.2 启用 Telnet 并拉起服务（直接调用本仓库 tools/02-inject.sh，避免多层引号转义出错）
SESSIONID="$SESSIONID" tools/02-inject.sh "factory_hm info telnet 1" "telnetd"
```

```bash
# 每条 Telnet 命令都必须成功，失败时停止后续步骤。
set -euo pipefail

# 2.3 Telnet 登录验证(密码=路由器后台密码,用户需提供)
#     脚本 tools/03-tel-cmd.sh(本仓库自带,基于 /dev/tcp)
ADMIN_PASSWORD_FILE="$PWD/.admin-password"
if [ -z "${ADMIN_PASSWORD:-}" ] && [ -r "$ADMIN_PASSWORD_FILE" ]; then
  ADMIN_PASSWORD=$(cat "$ADMIN_PASSWORD_FILE")
fi
if [ -z "${ADMIN_PASSWORD:-}" ]; then
  [ -t 0 ] || { echo '当前为非交互输入，请先设置 ADMIN_PASSWORD 或准备 .admin-password' >&2; exit 1; }
  read -r -s -p '输入原厂管理密码: ' ADMIN_PASSWORD || { echo '读取原厂管理密码失败' >&2; exit 1; }
  echo
fi
chmod +x tools/03-tel-cmd.sh
TPASS="$ADMIN_PASSWORD" tools/03-tel-cmd.sh -u root 'id' 'uname -a'
# 必须人工确认输出含 uid=0(root)，不能仅凭脚本退出码判断远端命令成功。
# 预期: uid=0(root) + BusyBox v1.30.1 + Welcome to JDBox Router
```

```bash
# dropbear 启动、公钥生成和安装任一步失败都停止流程。
set -euo pipefail

ADMIN_PASSWORD_FILE="$PWD/.admin-password"
if [ -z "${ADMIN_PASSWORD:-}" ] && [ -r "$ADMIN_PASSWORD_FILE" ]; then
  ADMIN_PASSWORD=$(cat "$ADMIN_PASSWORD_FILE")
fi
if [ -z "${ADMIN_PASSWORD:-}" ]; then
  [ -t 0 ] || { echo '当前为非交互输入，请先设置 ADMIN_PASSWORD 或准备 .admin-password' >&2; exit 1; }
  read -r -s -p '输入原厂管理密码: ' ADMIN_PASSWORD || { echo '读取原厂管理密码失败' >&2; exit 1; }
  echo
fi

# 2.4 拉起固件自带 dropbear(注意:绝对不能用 -R 参数,会因主机密钥已存在而崩溃退出)
TPASS="$ADMIN_PASSWORD" tools/03-tel-cmd.sh -u root 'netstat -tln | grep -q ":2222 " || /usr/sbin/dropbear -p 2222' 'netstat -tln | grep ":2222 "'
# 必须人工确认输出含 :2222，确认 dropbear 确实监听成功。

# 2.5 生成密钥对并安装公钥(老dropbear只认RSA;ed25519公钥不被支持)
if [ ! -s .ssh-key ]; then
  ssh-keygen -t rsa -b 2048 -f .ssh-key -N '' -q
elif [ ! -s .ssh-key.pub ]; then
  ssh-keygen -y -f .ssh-key > .ssh-key.pub
fi
PUB=$(awk '{print $1" "$2}' .ssh-key.pub)
TPASS="$ADMIN_PASSWORD" tools/03-tel-cmd.sh -u root \
  "mkdir -p /root/.ssh /etc/dropbear" \
  "echo \"$PUB\" > /root/.ssh/authorized_keys" \
  "echo \"$PUB\" > /etc/dropbear/authorized_keys" \
  "chmod 700 /root/.ssh" \
  "chmod 600 /root/.ssh/authorized_keys /etc/dropbear/authorized_keys"
unset ADMIN_PASSWORD
```

**SSH 兼容参数(全手册统一使用,缺一不可):**

```bash
SSHOPTS=(-i .ssh-key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
         -o HostKeyAlgorithms=ssh-rsa
         -o PubkeyAcceptedAlgorithms=+ssh-rsa
         -o ConnectTimeout=10)
# 登录:  ssh "${SSHOPTS[@]}" -p 2222 root@192.168.68.1 '<命令>'
# 拉取:  scp -O "${SSHOPTS[@]}" -P 2222 root@192.168.68.1:<远程> <本地>
# 推送:  scp -O "${SSHOPTS[@]}" -P 2222 <本地> root@192.168.68.1:<远程>
# 注意: 必须用 -O(传统SCP协议,该dropbear无sftp-server);必须 -p 2222 大写P变体
```

```bash
# 2.6 SSH 通道验证
if [ -z "${ASKPASS:-}" ] && [ -x "$PWD/askpass.sh" ] && [ -r "$PWD/.askpass.secret" ]; then ASKPASS="$PWD/askpass.sh"; fi
ASKPASS="${ASKPASS:-}" KEY="$PWD/.ssh-key" ROUTER_IP=192.168.68.1 PORT=2222 \
  tools/04-ssh-router.sh cmd 'echo SSH_OK && id && md5sum /etc/dropbear/authorized_keys'
```

**验证门 P2**:SSH_OK + uid=0(root)。

> 已知坑:即使 authorized_keys 内容/权限完全正确,该 dropbear 仍可能拒绝公钥认证(疑似编译精简)。
> 验证方法:若公钥被拒,改用 **askpass 密码通道**(`tools/04-ssh-router.sh` 与 `tools/05-backup-part.sh` 均原生支持 `ASKPASS` 环境变量):
```bash
umask 077
SSH_PASSWORD_FILE="$PWD/.admin-password"
if [ -z "${SSH_PASSWORD:-}" ] && [ -r "$SSH_PASSWORD_FILE" ]; then
  SSH_PASSWORD=$(cat "$SSH_PASSWORD_FILE")
fi
if [ -z "${SSH_PASSWORD:-}" ]; then
  [ -t 0 ] || { echo '当前为非交互输入，请先设置 SSH_PASSWORD 或准备 .admin-password' >&2; exit 1; }
  read -r -s -p '输入原厂管理密码: ' SSH_PASSWORD || { echo '读取原厂管理密码失败' >&2; exit 1; }
  echo
fi
ASKPASS_SECRET_FILE="$PWD/.askpass.secret"
printf '%s\n' "$SSH_PASSWORD" > "$ASKPASS_SECRET_FILE"
chmod 600 "$ASKPASS_SECRET_FILE"
unset SSH_PASSWORD
cat > askpass.sh <<EOF
#!/bin/sh
IFS= read -r ASKPASS_SECRET < "$ASKPASS_SECRET_FILE" || exit 1
printf '%s\n' "\$ASKPASS_SECRET"
EOF
chmod 700 askpass.sh
if ! ASKPASS="$PWD/askpass.sh" ROUTER_IP=192.168.68.1 PORT=2222 tools/04-ssh-router.sh cmd 'echo SSH_OK && id'; then
  rm -f "$ASKPASS_SECRET_FILE" askpass.sh
  echo 'SSH 密码通道验证失败（已清除缓存凭证，请核对密码后重试）' >&2
  exit 1
fi
# 后续 Phase 3/4 会自动发现当前目录的 askpass.sh 和 .askpass.secret。
```

## Phase 3 — 原厂分区断言与关键分区备份（强制，纯只读）

```bash
# 本阶段所有远程读写统一走 tools/04-ssh-router.sh。ASKPASS 有值时自动切换到密码通道。
set -euo pipefail
router_auth() {
  if [ -z "${ASKPASS:-}" ] && [ -x "$PWD/askpass.sh" ] && [ -r "$PWD/.askpass.secret" ]; then
    ASKPASS="$PWD/askpass.sh"
  fi
}
router_cmd() {
  router_auth
  ASKPASS="${ASKPASS:-}" KEY="$PWD/.ssh-key" ROUTER_IP=192.168.68.1 PORT=2222 \
    tools/04-ssh-router.sh cmd "$@"
}
router_get() {
  router_auth
  ASKPASS="${ASKPASS:-}" KEY="$PWD/.ssh-key" ROUTER_IP=192.168.68.1 PORT=2222 \
    tools/04-ssh-router.sh get "$@"
}
backup_part() {
  router_auth
  ASKPASS="${ASKPASS:-}" KEY="$PWD/.ssh-key" ROUTER_IP=192.168.68.1 PORT=2222 \
    tools/05-backup-part.sh "$@"
}

# 3.1 核对当前确为原厂 26 分区表（任一不符立即中止！）
router_cmd '
  set -e
  test "$(cat /sys/class/block/mmcblk0/queue/logical_block_size)" -eq 512
  n=1
  while [ "$n" -le 26 ]; do
    test -b "/dev/mmcblk0p$n"
    n=$((n + 1))
  done
  test ! -e /dev/mmcblk0p27
  check_slot() {
    test -b "/dev/$1"
    test "$(cat "/sys/class/block/$1/start")" -eq "$2"
    test "$(cat "/sys/class/block/$1/size")" -eq "$3"
    grep -Fxq "PARTNAME=$4" "/sys/class/block/$1/uevent"
  }
  check_slot mmcblk0p11 5154   1280   0:APPSBL
  check_slot mmcblk0p12 6434   1280   0:APPSBL_1
  check_slot mmcblk0p18 34338  12288  0:HLOS
  check_slot mmcblk0p19 46626  12288  0:HLOS_1
  check_slot mmcblk0p20 58914  122880 rootfs
  check_slot mmcblk0p21 181794 122880 rootfs_1
  echo "STOCK_LAYOUT_OK"
'

# 3.2 拉取当前真实 GPT（统一命名为 backup/p0_GPT.img）
umask 077
md5_file() {
  if command -v md5sum >/dev/null 2>&1; then
    md5sum "$1" | awk '{print $1}'
  else
    md5 -r "$1" | awk '{print $1}'
  fi
}
sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}
REMOTE_GPT_MD5=$(router_cmd 'dd if=/dev/mmcblk0 bs=512 count=34 of=/tmp/p0_GPT.img >/dev/null && md5sum /tmp/p0_GPT.img' | tail -n 1 | awk '{print $1}')
router_get /tmp/p0_GPT.img backup/p0_GPT.img
test "$(wc -c < backup/p0_GPT.img)" -eq 17408
LOCAL_GPT_MD5=$(md5_file backup/p0_GPT.img)
[[ "$REMOTE_GPT_MD5" =~ ^[0-9a-fA-F]{32}$ ]]
test "$REMOTE_GPT_MD5" = "$LOCAL_GPT_MD5"
echo "GPT_MD5_OK $LOCAL_GPT_MD5"
router_cmd 'rm -f /tmp/p0_GPT.img' || echo '警告：远端 GPT 临时文件清理失败' >&2

# 3.3 逐分区关键备份（使用 while read 兼容 bash 与 macOS zsh，内部含双侧 MD5 校验和精确大小检查）
while read -r pn name; do
  backup_part "$pn" "$name"
done <<'EOF'
1 SBL1
2 BOOTCONFIG
3 BOOTCONFIG1
4 QSEE
5 QSEE_1
6 DEVCFG
7 DEVCFG_1
8 CDT
9 CDT_1
10 APPSBLENV
11 APPSBL
12 APPSBL_1
13 ART
14 WIFIFW
15 WIFIFW_1
16 BTFW
17 BTFW_1
18 HLOS
19 HLOS_1
20 rootfs
21 rootfs_1
22 rootfs_data
EOF
# 大分区只留档头部。p25 不在本流程中备份（注意：分区号与名称分作两个独立参数）：
backup_part 23 plugin_head 0 4096
backup_part 24 log_head 0 4096
backup_part 26 storage_head 0 4096

# 3.4 强制保存的增强回滚资产。该镜像覆盖主 GPT、启动分区、双槽 APPSBL、ART、内核、rootfs 和 p22。
#     远端只读一遍，同时通过 fd 3 把原始流传回本地并计算远端 MD5，避免 p22 运行中落盘造成两次读取不一致：
router_cmd 'set -e; FD3=/proc/self/fd/3; [ -e "$FD3" ] || FD3=/dev/fd/3; dd if=/dev/mmcblk0 bs=512 count=566818 2>/dev/null | { tee "$FD3" | md5sum > /tmp/emmc_head.md5; } 3>&1' > backup/emmc-head.img
test "$(wc -c < backup/emmc-head.img)" -eq 290210816
REMOTE_HEAD_MD5=$(router_cmd 'cat /tmp/emmc_head.md5 && rm -f /tmp/emmc_head.md5' | tail -n 1 | awk '{print $1}')
LOCAL_HEAD_MD5=$(md5_file backup/emmc-head.img)
[[ "$REMOTE_HEAD_MD5" =~ ^[0-9a-fA-F]{32}$ ]]
test "$REMOTE_HEAD_MD5" = "$LOCAL_HEAD_MD5"
sha256_file backup/emmc-head.img > backup/emmc-head.img.sha256
test "$(sha256_file backup/emmc-head.img)" = "$(awk '{print $1}' backup/emmc-head.img.sha256)"
echo "EMMC_HEAD_OK md5=$LOCAL_HEAD_MD5"
```

**验证门 P3**：输出 `STOCK_LAYOUT_OK` + p1 到 p26 存在且无 p27 + `GPT_MD5_OK` + 全部分区行显示 `OK md5=...` + `emmc-head.img` 大小和 SHA-256 通过。任一失败立即中止。
**关键资产**：`backup/p11_APPSBL.img`、`backup/p12_APPSBL_1.img`（原厂 U-Boot）、`backup/p13_ART.img`（每台机唯一无线校准数据，绝不可丢失或混用）。

## Phase 4 — 不可逆写入双槽 U-Boot [需用户明确确认]

> **原厂分区原则**：只写 `p11`（`0:APPSBL`）与 `p12`（`0:APPSBL_1`），**绝对不写 GPT、不清零 `BOOTCONFIG`、不动 `ART`**。

**执行前必须向用户展示下表并等待明确回复"继续"：**

| 写入 | 目标 | 完成校验标准（优先 SHA-256，BusyBox 无 `sha256sum` 时自动降级 MD5） |
|---|---|---|
| `uboot-640k.bin`（655,360 字节） | `/dev/mmcblk0p11`（`0:APPSBL`） | SHA-256 `61d6aba6522356cf8a51b0ddbf5236eb482902626e3bfa157bec4cf1bcefa53b` / MD5 `abc37bfb1ab8889e092f905d1c5524af` |
| `uboot-640k.bin`（655,360 字节） | `/dev/mmcblk0p12`（`0:APPSBL_1`） | SHA-256 `61d6aba6522356cf8a51b0ddbf5236eb482902626e3bfa157bec4cf1bcefa53b` / MD5 `abc37bfb1ab8889e092f905d1c5524af` |

```bash
# Phase 4 也统一通过封装脚本执行，以便 ASKPASS 密码通道和公钥通道行为一致。
set -euo pipefail
router_auth() {
  if [ -z "${ASKPASS:-}" ] && [ -x "$PWD/askpass.sh" ] && [ -r "$PWD/.askpass.secret" ]; then
    ASKPASS="$PWD/askpass.sh"
  fi
}
router_cmd() {
  router_auth
  ASKPASS="${ASKPASS:-}" KEY="$PWD/.ssh-key" ROUTER_IP=192.168.68.1 PORT=2222 \
    tools/04-ssh-router.sh cmd "$@"
}
router_put() {
  router_auth
  ASKPASS="${ASKPASS:-}" KEY="$PWD/.ssh-key" ROUTER_IP=192.168.68.1 PORT=2222 \
    tools/04-ssh-router.sh put "$@"
}

# 4.1 推送 640 KiB U-Boot 到路由器并校验
router_put uboot-640k.bin /tmp/uboot-640k.bin
router_cmd '
  set -eu
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "/tmp/uboot-640k.bin" | awk '\''{print $1}'\'')
    test "$actual" = "61d6aba6522356cf8a51b0ddbf5236eb482902626e3bfa157bec4cf1bcefa53b"
  else
    actual=$(md5sum "/tmp/uboot-640k.bin" | awk '\''{print $1}'\'')
    test "$actual" = "abc37bfb1ab8889e092f905d1c5524af"
  fi
'

# 4.2 依次写入 U-Boot 双槽并逐槽整分区回读校验（任一步报错保持供电立即排查）
router_cmd '
  set -eu
  image=/tmp/uboot-640k.bin
  exp_sha=61d6aba6522356cf8a51b0ddbf5236eb482902626e3bfa157bec4cf1bcefa53b
  exp_md5=abc37bfb1ab8889e092f905d1c5524af
  verify_file() {
    if command -v sha256sum >/dev/null 2>&1; then
      actual=$(sha256sum "$1" | awk '\''{print $1}'\'')
      test "$actual" = "$exp_sha"
    else
      actual=$(md5sum "$1" | awk '\''{print $1}'\'')
      test "$actual" = "$exp_md5"
    fi
  }
  test "$(wc -c < "$image")" -eq 655360
  verify_file "$image"
  for partition in /dev/mmcblk0p11 /dev/mmcblk0p12; do
    dd if="$image" of="$partition" bs=512 count=1280
    sync
    verify_file "$partition"
  done
  echo "UBOOT_DUAL_SLOT_OK"
'
```

**验证门 P4**：两个槽位均输出 `OK` 且最后打印 `UBOOT_DUAL_SLOT_OK`。`[USER]` 之后：

> 1. 将 PC 网线改插到路由器的 **WAN 口**，并将 PC 有线网卡手动设为静态 IPv4 **`192.168.1.2`**、子网掩码 **`255.255.255.0`**、默认网关留空
> 2. **拔电源 → 按住机身 JOY 实体键（非针孔 Reset）→ 插电 → LED 闪烁结束后松手** → 通知 AI

## Phase 5 — U-Boot Web 上传固件 [需用户明确确认]

**执行前必须再次确认**。factory 上传会覆盖 `HLOS` 和 `rootfs` 双槽系统分区。必须确认已完成 P3、P4，通过了本地文件校验，并且接受刷写期间断电可能导致无法启动的风险。

```bash
# U-Boot 上传必须校验页面标识和明确的上传响应，禁止 POST 失败后继续流程。
set -euo pipefail

# 5.1 确认连通 U-Boot 恢复界面（监听 WAN 口 192.168.1.1，页脚应为 uboot2.0 version:25.02.06）
UBOOT_HTML=$(curl --fail --silent --show-error -m 10 --noproxy "*" "http://192.168.1.1/")
printf '%s' "$UBOOT_HTML" | grep -Fq 'Firmware update' || { echo 'U-Boot 页面缺少 Firmware update 标识' >&2; exit 1; }
printf '%s' "$UBOOT_HTML" | grep -Fq 'uboot2.0 version:25.02.06' || { echo 'U-Boot 版本页脚不匹配' >&2; exit 1; }

# 5.2 上传 factory.bin（推荐 [USER] 浏览器打开 http://192.168.1.1/ 上传，或使用下方 curl）：
test -s openwrt-factory.bin || { echo 'factory 文件不存在或为空' >&2; exit 1; }
UPLOAD_RESP=$(curl --fail --silent --show-error -m 550 --noproxy "*" -H "Expect:" \
  -F "firmware=@openwrt-factory.bin;type=application/octet-stream" \
  "http://192.168.1.1/")
if printf '%s' "$UPLOAD_RESP" | grep -Fq 'UPDATE FAILED'; then
  echo 'U-Boot 报告 UPDATE FAILED，停止流程' >&2
  exit 1
fi
printf '%s' "$UPLOAD_RESP" | grep -Fq 'UPDATE IN PROGRESS' || {
  echo '上传响应未确认 UPDATE IN PROGRESS，停止流程' >&2
  exit 1
}
```

> 说明：
> - 该 U-Boot 会自动把 `factory.bin` **双槽同刷**（`0:HLOS`+`rootfs` 与 `0:HLOS_1`+`rootfs_1`），看到 `UPDATE IN PROGRESS` 后**保持供电、不要刷新页面**，等待刷写完毕自动重启。
> - 不要使用 PowerShell 7 的 `Invoke-WebRequest -Form`（会被内置 lwIP 立即重置连接），命令行上传请用 `curl`。

**验证门 P5**：页面/响应显示 `UPDATE IN PROGRESS` 后保持供电并等待自动重启。重启后把网线换回 LAN、恢复 DHCP，确认能进入管理页、版本号与目标镜像一致、`/overlay` 正常挂载后才能进入 Phase 6。`UPDATE IN PROGRESS` 单独不能作为刷写成功证明。

## Phase 6 — OpenWrt 首次初始化（原厂分区版）

> ⚠️ **严禁执行任何大分区教程里的 `mkfs.ext4 /dev/mmcblk0p16`、`mkswap /dev/mmcblk0p17` 或 `fdisk` 新建 `p18`！** 原厂分区表中 `p16`/`p17` 是蓝牙固件、`p18` 是内核分区，误操作将直接变砖。

### 6.0 [USER] 换回 LAN 口并设置 OpenWrt 初始管理密码

1. 将电脑网线从路由器 **WAN 口**换回任意 **LAN 口**，并将电脑有线网卡恢复为 **DHCP 自动获取 IP**（首次启动加载 NSS 与无线固件约需 1~2 分钟）。
2. 浏览器访问 `http://192.168.1.1/`（若自动跳转 HTTPS 请忽略自签名证书警告），进入「系统 → 管理权」设置管理员密码并保存（新刷 OpenWrt 默认 `root` 无密码，请先完成设置再建立下方 SSH 密码通道）。

### 6.1 建立 OpenWrt 密码通道

```bash
set -euo pipefail
umask 077

ASKPASS_SECRET_FILE="$PWD/.askpass.secret"
if [ -z "${OWRT_PASSWORD:-}" ] && [ -r "$ASKPASS_SECRET_FILE" ]; then
  OWRT_PASSWORD=$(cat "$ASKPASS_SECRET_FILE")
fi
if [ -z "${OWRT_PASSWORD:-}" ]; then
  [ -t 0 ] || { echo '当前为非交互输入，请先设置 OWRT_PASSWORD 或准备 .askpass.secret' >&2; exit 1; }
  read -r -s -p '输入 OpenWrt 管理密码: ' OWRT_PASSWORD || { echo '读取 OpenWrt 管理密码失败' >&2; exit 1; }
  echo
fi
printf '%s\n' "$OWRT_PASSWORD" > "$ASKPASS_SECRET_FILE"
chmod 600 "$ASKPASS_SECRET_FILE"
cat > askpass.sh <<EOF
#!/bin/sh
IFS= read -r ASKPASS_SECRET < "$ASKPASS_SECRET_FILE" || exit 1
printf '%s\n' "\$ASKPASS_SECRET"
EOF
chmod 700 askpass.sh
unset OWRT_PASSWORD

ASKPASS="$PWD/askpass.sh"
SSH6_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
export SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
if ! ssh "${SSH6_OPTS[@]}" root@192.168.1.1 'set -e; df -h; block info'; then
  rm -f "$ASKPASS_SECRET_FILE" askpass.sh
  echo 'OpenWrt SSH 登录验证失败（已清除缓存凭证，请核对管理密码后重试）' >&2
  exit 1
fi
```

### 6.2 确认 overlay

确认 `/overlay` 已持久化挂载且不是 tmpfs。若从旧版其他 OpenWrt 刷入并残留旧配置，需要清空配置时必须先向用户说明 `firstboot -y` 会删除配置，获得明确确认后再执行。

```bash
set -euo pipefail
ASKPASS="${ASKPASS:-$PWD/askpass.sh}"
[ -x "$ASKPASS" ] || { echo "ASKPASS 不存在: $ASKPASS" >&2; exit 1; }
SSH6_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
export SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
ssh "${SSH6_OPTS[@]}" root@192.168.1.1 'set -e; grep -q " /overlay " /proc/mounts; df -h | grep overlay'
# 如确需清空旧配置，先单独确认后再执行：
# ssh "${SSH6_OPTS[@]}" root@192.168.1.1 'firstboot -y && reboot'
```

### 6.3 核对并配置 Wi-Fi

先执行核对块，确认 `radio0/radio1` 的实际频段。下面的默认值假设 `radio0` 是 2.4G、`radio1` 是 5G。如果实机输出相反，请在配置块中交换两个变量。

```bash
set -euo pipefail
ASKPASS="${ASKPASS:-$PWD/askpass.sh}"
[ -x "$ASKPASS" ] || { echo "ASKPASS 不存在: $ASKPASS" >&2; exit 1; }
SSH6_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
export SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
ssh "${SSH6_OPTS[@]}" root@192.168.1.1 'set -e; wifi status; iw phy | grep -E "^Wiphy|Band [12]:|\\* [0-9]+ MHz" | head -n 80'
```

确认映射后执行配置块。WiFi 密码可由当前环境的 `WIFI_PASSWORD` 提供，非交互执行时不要依赖 stdin。

```bash
set -euo pipefail
ASKPASS="${ASKPASS:-$PWD/askpass.sh}"
[ -x "$ASKPASS" ] || { echo "ASKPASS 不存在: $ASKPASS" >&2; exit 1; }
SSH6_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
export SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
RADIO_2G=${RADIO_2G:-radio0}
RADIO_5G=${RADIO_5G:-radio1}
if [ -z "${WIFI_PASSWORD:-}" ]; then
  [ -t 0 ] || { echo '当前为非交互输入，请先设置 WIFI_PASSWORD' >&2; exit 1; }
  read -r -s -p '输入 WiFi 密码: ' WIFI_PASSWORD || { echo '读取 WiFi 密码失败' >&2; exit 1; }
  echo
fi
printf '%s\n' "$WIFI_PASSWORD" | ssh "${SSH6_OPTS[@]}" root@192.168.1.1 "set -e; IFS= read -r WIFI_PASSWORD || exit 1; uci set wireless.$RADIO_2G.country=\"CN\"; uci set wireless.$RADIO_5G.country=\"CN\"; uci set wireless.$RADIO_2G.htmode=\"HE40\"; uci set wireless.$RADIO_5G.htmode=\"HE160\"; uci set wireless.default_$RADIO_2G.disabled=\"0\"; uci set wireless.default_$RADIO_5G.disabled=\"0\"; uci set wireless.default_$RADIO_2G.ssid=\"Houyi-2G\"; uci set wireless.default_$RADIO_5G.ssid=\"Houyi-5G\"; uci set wireless.default_$RADIO_2G.encryption=\"psk2\"; uci set wireless.default_$RADIO_5G.encryption=\"psk2\"; uci set wireless.default_$RADIO_2G.key=\"\$WIFI_PASSWORD\"; uci set wireless.default_$RADIO_5G.key=\"\$WIFI_PASSWORD\"; uci commit wireless; wifi reload"
unset WIFI_PASSWORD
```

### 6.4 查看并启用 NSS

先查看状态，向用户展示结果并取得明确启用确认。

```bash
set -euo pipefail
ASKPASS="${ASKPASS:-$PWD/askpass.sh}"
[ -x "$ASKPASS" ] || { echo "ASKPASS 不存在: $ASKPASS" >&2; exit 1; }
SSH6_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
export SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
ssh "${SSH6_OPTS[@]}" root@192.168.1.1 'set -e; echo "nss.general.enabled=$(uci -q get nss.general.enabled || true)"; echo "nss.general.wifi_offload=$(uci -q get nss.general.wifi_offload || true)"; if command -v nss-status >/dev/null 2>&1; then nss-status; fi'
```

取得明确确认后执行下面的重启块。它会记录重启前内核 `boot_id`，等待至少 15 秒，再用连接超时和重启后 `boot_id` 变化确认已进入新系统实例，最长等待 120 秒。

```bash
set -euo pipefail
ASKPASS="${ASKPASS:-$PWD/askpass.sh}"
[ -x "$ASKPASS" ] || { echo "ASKPASS 不存在: $ASKPASS" >&2; exit 1; }
SSH6_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
export SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
BEFORE_BOOT_ID=$(ssh "${SSH6_OPTS[@]}" root@192.168.1.1 'cat /proc/sys/kernel/random/boot_id')
test -n "$BEFORE_BOOT_ID"
set +e
ssh "${SSH6_OPTS[@]}" root@192.168.1.1 "set -e; uci set nss.general.enabled='1'; uci set nss.general.wifi_offload='1'; uci commit nss; uci set 'firewall.@defaults[0].flow_offloading=0'; uci set 'firewall.@defaults[0].flow_offloading_hw=0'; uci commit firewall; uci set network.globals.packet_steering='0'; uci commit network; reboot"
REBOOT_RC=$?
set -e
if [ "$REBOOT_RC" -ne 0 ] && [ "$REBOOT_RC" -ne 255 ]; then
  echo "重启命令失败，SSH 返回码=$REBOOT_RC" >&2
  exit "$REBOOT_RC"
fi
sleep 15
SSH6_READY=0
attempt=1
while [ "$attempt" -le 24 ]; do
  if CURRENT_BOOT_ID=$(ssh "${SSH6_OPTS[@]}" root@192.168.1.1 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null) && [ -n "$CURRENT_BOOT_ID" ] && [ "$CURRENT_BOOT_ID" != "$BEFORE_BOOT_ID" ]; then
    SSH6_READY=1
    break
  fi
  sleep 5
  attempt=$((attempt + 1))
done
test "$SSH6_READY" -eq 1 || { echo '重启后 SSH 在 120 秒内未确认新系统实例' >&2; exit 1; }
```

### 6.5 纯无线 AP 配置

在 LuCI 或 UCI 中将 LAN 改为上级同网段静态 IP，包含网关与 DNS。关闭 LAN DHCP、DHCPv6 和 RA，可将 WAN 口并入 `br-lan` 网桥，并视需要停用 firewall、odhcpd 和 dnsmasq，最后再接上级网线。

### 6.6 最终验证

```bash
set -euo pipefail
ASKPASS="${ASKPASS:-$PWD/askpass.sh}"
[ -x "$ASKPASS" ] || { echo "ASKPASS 不存在: $ASKPASS" >&2; exit 1; }
SSH6_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5)
export SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0
ssh "${SSH6_OPTS[@]}" root@192.168.1.1 'set -e; grep -q " /overlay " /proc/mounts; df -h | grep overlay; wifi status | head -n 40; if command -v nss-status >/dev/null 2>&1; then nss-status; else ls /sys/kernel/debug/qca-nss-drv/ 2>/dev/null | head -n 10; fi; echo "nss.general.enabled=$(uci -q get nss.general.enabled || true)"; echo "nss.general.wifi_offload=$(uci -q get nss.general.wifi_offload || true)"; uptime'
```

**验证门 P6**：`/overlay` 正常持久挂载 + Wi-Fi 接口 UP + NSS 启用且重启后配置保留。

完成验证后清理本地认证材料：

```bash
unset ASKPASS_SECRET SSH_ASKPASS SSH_ASKPASS_REQUIRE DISPLAY
rm -f askpass.sh .askpass.secret .admin-password .ssh-key .ssh-key.pub
```

> **后续在线升级**：确认固件包含 `sysupgrade.bin` 与原厂分区 `platform.sh` 支持后，日后可直接在 LuCI「系统 → 备份与升级」上传 `*-squashfs-sysupgrade.bin` 在线升级（按 `0:BOOTCONFIG` 自动写入当前槽位并保留配置）。

## 常见故障速查

| 症状 | 原因与处理 |
|---|---|
| 原厂后台调试调用返回 `status:4` | 命令含 `;`/`>>`/管道被拒 → 拆成单条命令 |
| 23 端口连不上 | `telnetd` 未起 → 重新拉起；会话过期 → 重新取 `sessionid` |
| `dropbear -R` 后 SSH 握手被断 | `-R` 与已存在主机密钥冲突 → 去掉 `-R` 重启 `dropbear` |
| SSH 报 `no matching host key type` | 老 `dropbear` 兼容问题 → 加 `-o HostKeyAlgorithms=ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa` |
| `scp` 报 `sftp-server not found` | 加 `-O` 走传统 SCP 协议 |
| `ed25519` 公钥被拒 | 老 `dropbear` 不支持 → 用 RSA 2048，或改用 askpass 密码登录 |
| 打不开 U-Boot `192.168.1.1` | 确认网线接在 **WAN 口**、PC 设静态 `192.168.1.2/24`（无网关）、按住的是 **JOY 实体键** |
| 刷完蓝灯常亮但无 DHCP | 确认网线已换回 **LAN 口**、PC 恢复 DHCP；若曾有旧 overlay 配置，进 SSH 执行 `firstboot -y && reboot` |
| WiFi 搜不到信号 | OpenWrt 默认 `disabled='1'` → 执行 Phase 6.3 启用 |
| 测速 CPU 占用高 / NSS 未生效 | 确认已执行 Phase 6.4 开启 `nss.general.enabled=1` 并关闭 `flow_offloading` / `packet_steering` |
| 完全变砖（PC 连不上） | 用 Phase 3 备份 + TTL 串口（`jdqca` 中断）恢复原厂 |

## 回原厂（可选）

```bash
# SSH 进任意可启动系统（或 U-Boot 下用 TFTP），把 backup/ 里的镜像 dd 回对应分区：
# dd if=backup/p11_APPSBL.img   of=/dev/mmcblk0p11 bs=512 count=1280
# dd if=backup/p12_APPSBL_1.img of=/dev/mmcblk0p12 bs=512 count=1280
# dd if=backup/p0_GPT.img       of=/dev/mmcblk0    bs=512 count=34
# backup/emmc-head.img 是前 566,818 个扇区的增强回滚资产，覆盖 GPT、启动分区、ART、内核、rootfs 和 p22，
# 可在具备足够存储空间的救援系统中按 bs=512 写回 /dev/mmcblk0 的对应起始区域。
# HLOS / rootfs / ART 等同理，全部回刷并 sync 后重启即恢复原厂系统
```
