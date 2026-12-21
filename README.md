# 京东云后羿 RE-CS-03 免拆刷 OpenWrt（原厂分区 · AI 自动化版）

把京东云无线宝 AX3000「后羿」（`RE-CS-03`）免拆机刷成带 **NSS 硬件加速** 的 OpenWrt 路由器（**保持原厂 eMMC 双槽分区表，不改 GPT、不清 `BOOTCONFIG`**，适合纯主路由 / 纯无线 AP，原生支持 LuCI `sysupgrade.bin` 在线升级）。整个流程专为 **AI 代理辅助执行** 设计，人类需要在物理操作和破坏性步骤前完成确认。

> ⚠️ 仅供刷自己拥有的设备。刷机将终止原厂服务、失去保修，有变砖风险。手册会保存关键分区和 eMMC 头部镜像，仍需妥善保存备份并准备 TTL 救援条件。

## 🚀 快速开始（AI 用户）

1. 确认条件：
   - 京东云后羿 `RE-CS-03`（保持原厂 eMMC 分区表），已验证原厂版本 `4.3.1.r4318`、`4.5.3.r4532`、`4.5.3.r4546`。更高版本未验证时停止注入
   - macOS / Linux（需要 Bash、curl、ssh、scp、ssh-keygen、摘要工具和 Python 3）或 Windows（Git Bash，需自行确认工具兼容），网线直连路由器
   - 一个能执行命令的 AI 编程代理（Claude Code / Antigravity 等）
2. 把 [AI_RUNBOOK.md](AI_RUNBOOK.md) 交给 AI，说：

   > **"阅读 AI_RUNBOOK.md，按手册帮我把局域网里的京东云后羿路由器按原厂分区方案刷成 OpenWrt"**

3. 你需要准备或指定已校验的 `factory.bin` 固件，完成登录和备份确认，按一次 JOY 键，并在上传前确认破坏性操作。全程约 20~40 分钟。

## 📦 最终成果

| 项目 | 刷机前 | 刷机后（原厂分区方案） |
|---|---|---|
| 系统 | JDCOS（原厂定制系统） | OpenWrt NSS（Linux 6.18，高通 NSS 硬件卸载） |
| 分区布局 | 原厂 26 分区双槽 GPT | **保持原厂双槽 GPT 不变**（免动分区表，原生支持 `sysupgrade.bin` 在线升级） |
| WiFi | 受限 | 双频可配置，实际频段和 `htmode` 需首次启动后用 `wifi status`、`iw phy` 核对，支持无线 NSS 卸载 |
| 定位 | 不可控 | 纯主路由或纯无线 AP，零运营商后台干预 |

## 📖 手册结构

- **[AI_RUNBOOK.md](AI_RUNBOOK.md)** — AI 执行手册（核心）：7 个 Phase、原厂分区断言、每步验证门、SHA-256/MD5 校验值与风险确认
- **tools/** — Bash 辅助脚本。不同系统的 `timeout`、`/dev/tcp` 和摘要命令可能存在差异，使用前请完成 Phase 0 检查：
  - `02-inject.sh` — 原厂维护调试入口调用封装
  - `03-tel-cmd.sh` — `/dev/tcp` 版 telnet 命令执行器
  - `04-ssh-router.sh` — 老版 `dropbear` 兼容 SSH/SCP 封装
  - `05-backup-part.sh` — 分区备份（远端与本地双侧 MD5、精确大小校验，支持前导零十进制参数）
  - `06-pull-part.sh` — 指定字节流拉取辅助脚本（精确字节流读取，支持 timeout、gtimeout 或 Python 回退）
- 原厂固件、U-Boot、OpenWrt 镜像不入库（版权与体积），手册 Phase 1 含下载、自编译固件指定与校验命令

## ✅ 本地检查

在仓库根目录执行 `bash tests/test_tools.sh`，会检查所有 tools 脚本语法、AI_RUNBOOK 代码块、关键安全门，以及 RPC、Telnet、分区备份和前导零参数的 Mock 回归。GitHub Actions 会在 push 和 pull request 时自动运行同一套检查。Phase 1 默认使用 `FACTORY_LAYOUT=stock`，自编译的原厂分区镜像应保留默认魔数校验。只有确认使用其他布局时才显式设置 `FACTORY_LAYOUT=custom`。

## 🛡️ 防砖设计

1. **不动分区表**：不刷第三方改版 GPT，不清零 `BOOTCONFIG`，不动 `0:ART`；写 U-Boot 前强制逐项断言 `p11`/`p12`/`p18`/`p19`/`p20`/`p21` 的起始扇区与长度
2. **写入前备份**：先完成原厂关键分区备份（双侧 MD5 校验）+ `0:ART` 无线校准数据单独留档 + eMMC 头部镜像，未通过校验门禁止写盘
3. **镜像预校验**：U-Boot 镜像 SHA-256 校验并补零至精确 640 KiB（与 `0:APPSBL` 分区严格等大，绝不越界），factory 额外检查大小、SHA-256、FIT/DTB 与 SquashFS 魔数
4. **写入时回读**：`p11` / `p12` 双槽依次写入，每槽 `sync` 后整分区回读比对 SHA-256（兼容 BusyBox 自动降级 MD5）
5. **上传安全门**：U-Boot 页面必须匹配版本页脚，上传响应必须明确出现 `UPDATE IN PROGRESS`，出现 `UPDATE FAILED` 立即停止
6. **兜底救援**：`pmyy-wt` 双槽不死 U-Boot Web 恢复（WAN 口 `http://192.168.1.1/`）+ TTL 串口（`jdqca`）双救援路径

## 🙏 致谢

- 免拆原厂分区路线与实机验收：[DeperTan/houyi-re-cs-03-openwrt](https://github.com/DeperTan/houyi-re-cs-03-openwrt)
- 双槽不死 U-Boot 与 NSS 自动构建：[pmyy-wt/jdc_re-cs-03](https://github.com/pmyy-wt/jdc_re-cs-03)
- IPQ5018 新内核 NSS 上游：[kuncy7/openwrt-nss-edma](https://github.com/kuncy7/openwrt-nss-edma)
- 原始 Runbook 框架与社区参考：恩山无线论坛、[godsun.pro](https://godsun.pro/blog/jdc-ax3000.html) · [gwrt.uk](https://gwrt.uk/jdc-ax3000.html)

## License

[MIT](LICENSE) — 使用本仓库造成的一切后果由使用者自行承担。
