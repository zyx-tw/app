<!-- 翻译自 README.md @ 7c6798e。只翻 "For AI agents" 以上的章节，英文版更新时一起改。 -->

<div align="center">

<h1>app</h1>

<p><strong>kilo 和 trip：zyx.tw 的 Apple app，放在同一个 repo。</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/app/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/app/actions)
[![macOS](https://img.shields.io/badge/macOS-26%2B-000000?style=flat-square&logo=apple)](#)
[![License](https://img.shields.io/github/license/zyx-tw/app?style=flat-square)](LICENSE)

[English](README.md) | [繁體中文](README.zh-TW.md) | **简体中文**

</div>

这个 repo 有 2 个产品。kilo 在 Mac 和 iPhone 上显示整天跑在 Linux 主机上的 Claude Code session。trip 是 [trip.zyx.tw](https://trip.zyx.tw) 的 iPhone app。

## 功能

- **跟着 Claude Code session**：主机上的 kilod 保管 session，Mac 和 iPhone 看到同一组标签页。
- **用 Claude Code 的斜杠命令**：Mac 上 `/model`、`/effort`、`/usage`、`/mcp`、`/resume` 等都是面板。
- **让 agent 操作 Mac**：Kilo.app 内含 [stick](https://github.com/zyx1121/stick) 的桌面 daemon。Ctrl+Option+F12 暂停。
- **合上盖子也不睡**：Dopamine 开关执行 `pmset -a disablesleep 1`。
- **在 iPhone 上跟 Kilo 对话**：zyx app 打开就是 kilod 保存的那一个对话。
- **在 iPhone 上规划旅行**：trip app 显示行程地图，分享菜单把帖子送进行程的收件箱。

## 快速开始

在 Linux 主机上（第 1 次，以及每次改 kilod 之后）：

```sh
scripts/kilo-install.sh
```

在 Mac 上：

```sh
scripts/zyx.sh install
```

Kilo.app 打开后显示主机上的标签页。第 1 次启动时，它会把自己加入登录项。

### 更新

两边都从同一个 commit 更新：

1. 在主机上运行 `git pull`，再运行 `scripts/kilo-install.sh`。它会重启 kilod，打开的标签页会回来。
2. 在 Mac 上运行 `git pull`，再运行 `scripts/zyx.sh install`。
3. 查看正在运行的版本：主机上运行 `kilod --version`，Mac 上点 Kilo > About Kilo。

两边都回答版本、git commit 与构建时间。About Kilo 也显示它连接的 kilod。commit 结尾是 `-dirty` 的，表示构建时有尚未 commit 的改动。

### 版本

Kilo.app 与 kilod 之间用一套协议通信，编号从 `v1` 起。已知会让旧版 Kilo.app 或 kilod 坏掉的改动，会把编号加 1。

- **同一个 commit**：测试过。两边一起更新。
- **不同 commit、同一个协议**：应该能用，但没测试过。About Kilo 会注明。
- **不同协议**：已知会坏。Kilo.app 启动时通知 1 次，About Kilo 也会写，并指出哪一边太旧。
- **加协议编号之前构建的 kilod**：当作 `v1`。

### 没有 Developer ID 的安装

`scripts/zyx.sh install` 需要我们的 Developer ID 证书，我们也不发布签好的版本。没有证书时，从源码构建并用 ad hoc 签名：

```sh
scripts/zyx.sh install --ad-hoc
```

- **权限**：macOS 把每个 ad hoc 版本都当成新 app。每次更新后，stick 第 1 次用到时，系统会再问一次屏幕录制与辅助功能。
- **旧的授权**：系统设置可能仍显示已开启，但已经对不上。每次更新后运行 `tccutil reset ScreenCapture tw.zyx.app` 与 `tccutil reset Accessibility tw.zyx.app` 清掉。
- **防呆**：ad hoc 版本不会覆盖用 Developer ID 签名的 Kilo.app。要换，先自己删掉那一份。
- **原地运行**：`scripts/zyx.sh run --ad-hoc` 只构建并启动，不安装。

## 使用

- **主机**：Kilo.app 跟着 ssh alias `kilo`。设置 `ZYX_KILO_HOST` 可以改跟别的主机。
- **标签页在上方**：显示 > Tabs on Top 把标签页排成窗口顶部下的一行，取代侧栏。
- **开关**：Stick 和 Dopamine 在 kilo 菜单和 Dock 菜单里。打勾表示开着。
- **iPhone**：连上 iPhone，执行 `iOS/dev.sh`（kilo）、`SCHEME=Zyx iOS/dev.sh`（zyx）或 `SCHEME=Trip iOS/dev.sh`（trip）。

## 工作原理

- **kilod**：主机上的 systemd 服务。每个打开的标签页跑 1 个 `stream-json` 的 `claude -p`，标签页存在 `/var/lib/kilo/tabs.json`。
- **Mac**：Kilo.app 用 `ssh -W` 连到 kilod 的 Unix socket，主机上不跑任何 client 程序。
- **iPhone**：kilod 在主机的 tailnet 地址上提供 HTTP。只回应你自己、带着 token 的 iOS 设备（`tailscale whois`）。
- **Sudoers 规则**：第 1 次切换 Dopamine 会问 1 次管理员密码。kilo 接着安装 `/etc/sudoers.d/zyx`，只允许 `pmset -a disablesleep 0` 和 `1`。

要移除规则，执行 `sudo rm /etc/sudoers.d/zyx`。

## 权限

### 模式

主机决定每个标签页的 Claude Code 用哪个 permission mode 启动：kilod 环境变量 `KILO_PERMISSION_MODE`，例如在 `kilo.service` 的 drop-in 写 `Environment=KILO_PERMISSION_MODE=auto`。

- **没设置**：`bypassPermissions`，跟以前一样。
- **可用值**：Claude Code 文档列出的模式：`default`(或 `manual`)、`acceptEdits`、`plan`、`auto`、`dontAsk`、`bypassPermissions`。
- **不认识的值**：kilod 不启动，日志写原因。不会退回别的模式。
- **何时生效**：kilod 启动时读取。重启 kilod 后，标签页再启动时应用；打开的标签页到那时才换。
- **看得到**：Kilo.app 的 `/permissions` 显示每个标签页的模式。
- **提问**：`bypassPermissions` 以外的模式，Claude Code 的每个提问都等你回答，kilod 不代答。

### Bypassed

`bypassPermissions` 模式下 Claude Code 仍会问几种事，由 kilod 代答。settings 的规则在标签页里的效果：

- **deny**：拦下调用。Claude Code 在 kilod 看到之前就应用。
- **ask**：调用等你在 Kilo.app 或 iPhone 点允许或拒绝。kilod 不代答。
- **allow**：没有作用，因为每个调用本来就放行。

kilod 自己代答的：

- **`Bash` 与 `SendMessage` 的安全检查**：Claude Code 看不懂的 `rm`、发给另一个 session 的消息。kilod 放行，每次记一行日志(`allowed ... tool=... reason=...`，不记输入)。
- **ask 规则优先**：只要有 `ask` 规则指名 `Bash`，`Bash` 的安全检查也一律等你。Claude Code 的 hook 不说为什么问，kilod 分不出两者。
- **读不了的 settings**：每个请求都等你。
- **其他工具**：其他工具的权限请求一律等你。

kilod 读 `ask` 规则的位置：managed settings、`~/.claude/settings.json`、账号的 `settings.json`，以及工作文件夹与每一层上层的 `.claude/settings.json`、`.claude/settings.local.json`。

## For AI agents

给 AI agent 的结构化信息与开发说明在[英文版](README.md#for-ai-agents)。

## 许可证

[MIT](LICENSE)
