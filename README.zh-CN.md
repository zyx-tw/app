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
- **让 agent 操作 Mac**：kilo.app 内含 [stick](https://github.com/zyx1121/stick) 的桌面 daemon。Ctrl+Option+F12 暂停。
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
scripts/kilo.sh install
```

kilo.app 打开后显示主机上的标签页。第 1 次启动时，它会把自己加入登录项。

## 使用

- **主机**：kilo.app 跟着 ssh alias `kilo`。设置 `ZYX_KILO_HOST` 可以改跟别的主机。
- **开关**：Stick 和 Dopamine 在 kilo 菜单和 Dock 菜单里。打勾表示开着。
- **iPhone**：连上 iPhone，执行 `iOS/dev.sh`（kilo）、`SCHEME=Zyx iOS/dev.sh`（zyx）或 `SCHEME=Trip iOS/dev.sh`（trip）。

## 工作原理

- **kilod**：主机上的 systemd 服务。每个打开的标签页跑 1 个 `stream-json` 的 `claude -p`，标签页存在 `/var/lib/kilo/tabs.json`。
- **Mac**：kilo.app 用 `ssh -W` 连到 kilod 的 Unix socket，主机上不跑任何 client 程序。
- **iPhone**：kilod 在主机的 tailnet 地址上提供 HTTP。只回应你自己、带着 token 的 iOS 设备（`tailscale whois`）。
- **Sudoers 规则**：第 1 次切换 Dopamine 会问 1 次管理员密码。kilo 接着安装 `/etc/sudoers.d/zyx`，只允许 `pmset -a disablesleep 0` 和 `1`。

要移除规则，执行 `sudo rm /etc/sudoers.d/zyx`。

## For AI agents

给 AI agent 的结构化信息与开发说明在[英文版](README.md#for-ai-agents)。

## 许可证

[MIT](LICENSE)
