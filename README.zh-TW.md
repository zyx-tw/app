<!-- 翻譯自 README.md @ 7c6798e。只翻 "For AI agents" 以上的章節，英文版更新時一起改。 -->

<div align="center">

<h1>app</h1>

<p><strong>kilo 和 trip：zyx.tw 的 Apple app，放在同一個 repo。</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/app/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/app/actions)
[![macOS](https://img.shields.io/badge/macOS-26%2B-000000?style=flat-square&logo=apple)](#)
[![License](https://img.shields.io/github/license/zyx-tw/app?style=flat-square)](LICENSE)

[English](README.md) | **繁體中文** | [简体中文](README.zh-CN.md)

</div>

這個 repo 有 2 個產品。kilo 在 Mac 和 iPhone 上顯示整天跑在 Linux 主機上的 Claude Code session。trip 是 [trip.zyx.tw](https://trip.zyx.tw) 的 iPhone app。

## 功能

- **跟著 Claude Code session**：主機上的 kilod 保管 session，Mac 和 iPhone 看到同一組分頁。
- **用 Claude Code 的斜線指令**：Mac 上 `/model`、`/effort`、`/usage`、`/mcp`、`/resume` 等都是面板。
- **讓 agent 操作 Mac**：kilo.app 內含 [stick](https://github.com/zyx1121/stick) 的桌面 daemon。Ctrl+Option+F12 暫停。
- **闔上蓋子也不睡**：Dopamine 開關執行 `pmset -a disablesleep 1`。
- **在 iPhone 上跟 Kilo 對話**：zyx app 打開就是 kilod 保存的那一個對話。
- **在 iPhone 上規劃旅行**：trip app 顯示行程地圖，分享選單把貼文送進行程的收件匣。

## 快速開始

在 Linux 主機上（第 1 次，以及每次改 kilod 之後）：

```sh
scripts/kilo-install.sh
```

在 Mac 上：

```sh
scripts/kilo.sh install
```

kilo.app 打開後顯示主機上的分頁。第 1 次啟動時，它會把自己加進登入項目。

## 使用

- **主機**：kilo.app 跟著 ssh alias `kilo`。設定 `ZYX_KILO_HOST` 可以改跟別台。
- **開關**：Stick 和 Dopamine 在 kilo 選單和 Dock 選單裡。打勾代表開著。
- **iPhone**：接上 iPhone，執行 `iOS/dev.sh`（kilo）、`SCHEME=Zyx iOS/dev.sh`（zyx）或 `SCHEME=Trip iOS/dev.sh`（trip）。

## 運作方式

- **kilod**：主機上的 systemd 服務。每個開著的分頁跑 1 個 `stream-json` 的 `claude -p`，分頁存在 `/var/lib/kilo/tabs.json`。
- **Mac**：kilo.app 用 `ssh -W` 連到 kilod 的 Unix socket，主機上不跑任何 client 程式。
- **iPhone**：kilod 在主機的 tailnet 位址上提供 HTTP。只回應你自己、帶著 token 的 iOS 裝置（`tailscale whois`）。
- **Sudoers 規則**：第 1 次切換 Dopamine 會問 1 次管理員密碼。kilo 接著安裝 `/etc/sudoers.d/zyx`，只允許 `pmset -a disablesleep 0` 和 `1`。

要移除規則，執行 `sudo rm /etc/sudoers.d/zyx`。

## For AI agents

給 AI agent 的結構化資訊與開發說明在[英文版](README.md#for-ai-agents)。

## 授權

[MIT](LICENSE)
