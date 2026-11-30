<!-- 翻译自 README.md @ f4f0fda。只翻 "For AI agents" 以上的章节，英文版更新时一起改。 -->

<div align="center">

<h1>zyx</h1>

<p><strong>MacBook 刘海里的灵动岛，加上它的 iPhone app。</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/app/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/app/actions)
[![macOS](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple)](#)
[![License](https://img.shields.io/github/license/zyx-tw/app?style=flat-square)](LICENSE)

[English](README.md) | [繁體中文](README.zh-TW.md) | **简体中文**

</div>

zyx 把刘海变成灵动岛，放你的 Claude Code session 和几个 Mac 工具。同一个 app 的 iPhone 版，在 tailnet 上任何地方都能操作这些 session。

## 功能

- **列出 Claude Code session**：每个 session 有自己的像素角色、状态和维持时间。点一下打开它的 tmux 标签页。
- **用 iPhone 操作 session**：读对话、附照片或文件发消息，对话框点一下就回答。锁屏的实时活动会显示 session。
- **合盖时让 Mac 保持唤醒**：Dopamine 开关执行 `pmset -a disablesleep 1`。
- **内置 [stick](https://github.com/zyx1121/stick) 的桌面 daemon**：让 agent 看得到、操作得了这台 Mac。Ctrl+Option+F12 暂停。
- **在 iPhone 规划旅行**：使用 [trip.zyx.tw](https://trip.zyx.tw)。分享菜单会把帖子送进旅行的收件箱。

## 快速开始

```sh
git clone https://github.com/zyx-tw/app && cd app
scripts/install.sh
```

灵动岛会出现在刘海上。指向它，它会变大并列出 session。zyx 第一次启动时会把自己加进登录项。

## 使用方式

- **通知**：把 `scripts/claude-stop-hook.sh` 设为 `~/.claude/settings.json` 的 `Stop` hook。session 完成一轮时，灵动岛会显示通知。
- **新 session**：点灵动岛，再点 New session。新的 tmux 标签页会打开 Claude Code。
- **iPhone**：连上 iPhone，执行 `iOS/dev.sh`。它会构建、签名并安装 app。
- **实时活动**：把 Apple 的推送密钥放进 `~/Library/Application Support/zyx/`，文件名 `apns.p8` 和 `apns.json`。没有密钥，Mac 就不推送。

## 运作方式

- **Session**：灵动岛每秒读 `~/.claude/sessions/<pid>.json`，用 tmux 标签页标题命名每个 session。
- **遥控**：Mac 在 tailnet 地址的 9878 端口提供 HTTP。它只响应你自己带着 token 的 iOS 设备（`tailscale whois`）。
- **Dopamine**：每次打开工具，zyx 都从 `pmset -g` 读 `SleepDisabled`，再用 `sudo -n /usr/bin/pmset` 设置。
- **sudoers 规则**：第一次切换会要求输入一次管理员密码。zyx 接着安装 `/etc/sudoers.d/zyx`，只允许 `pmset -a disablesleep 0` 与 `1`。管理员的密码会把规则给当前用户，即使他不是管理员。

要移除规则，执行 `sudo rm /etc/sudoers.d/zyx`。

## 其他

给 AI agent 的结构化信息与开发说明在[英文版](README.md#for-ai-agents)。

## 许可证

[MIT](LICENSE)
