<!-- 翻譯自 README.md @ f4f0fda。只翻 "For AI agents" 以上的章節，英文版更新時一起改。 -->

<div align="center">

<h1>zyx</h1>

<p><strong>MacBook 劉海裡的動態島，加上它的 iPhone app。</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/app/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/app/actions)
[![macOS](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple)](#)
[![License](https://img.shields.io/github/license/zyx-tw/app?style=flat-square)](LICENSE)

[English](README.md) | **繁體中文** | [简体中文](README.zh-CN.md)

</div>

zyx 把劉海變成動態島，放你的 Claude Code session 和幾個 Mac 工具。同一個 app 的 iPhone 版，在 tailnet 上任何地方都能操作這些 session。

## 功能

- **列出 Claude Code session**：每個 session 有自己的像素角色、狀態和維持時間。點一下打開它的 tmux 分頁。
- **用 iPhone 操作 session**：讀對話、附照片或檔案送訊息，對話框點一下就回答。鎖定畫面的即時動態會顯示 session。
- **闔蓋時讓 Mac 保持清醒**：Dopamine 開關執行 `pmset -a disablesleep 1`。
- **內建 [stick](https://github.com/zyx1121/stick) 的桌面 daemon**：讓 agent 看得到、操作得了這台 Mac。Ctrl+Option+F12 暫停。
- **在 iPhone 規劃旅行**：使用 [trip.zyx.tw](https://trip.zyx.tw)。分享選單會把貼文送進旅行的收件匣。

## 快速開始

```sh
git clone https://github.com/zyx-tw/app && cd app
scripts/install.sh
```

動態島會出現在劉海上。指向它，它會變大並列出 session。zyx 第一次啟動時會把自己加進登入項目。

## 使用方式

- **通知**：把 `scripts/claude-stop-hook.sh` 設成 `~/.claude/settings.json` 的 `Stop` hook。session 做完一輪時，動態島會顯示通知。
- **新 session**：點動態島，再點 New session。新的 tmux 分頁會開啟 Claude Code。
- **iPhone**：接上 iPhone，執行 `iOS/dev.sh`。它會建置、簽章並安裝 app。
- **即時動態**：把 Apple 的推播金鑰放進 `~/Library/Application Support/zyx/`，檔名 `apns.p8` 和 `apns.json`。沒有金鑰，Mac 就不推播。

## 運作方式

- **Session**：動態島每秒讀 `~/.claude/sessions/<pid>.json`，用 tmux 分頁標題命名每個 session。
- **遙控**：Mac 在 tailnet 位址的 9878 port 提供 HTTP。它只回應你自己帶著 token 的 iOS 裝置（`tailscale whois`）。
- **Dopamine**：每次打開工具，zyx 都從 `pmset -g` 讀 `SleepDisabled`，再用 `sudo -n /usr/bin/pmset` 設定。
- **sudoers 規則**：第一次切換會要求輸入一次管理員密碼。zyx 接著安裝 `/etc/sudoers.d/zyx`，只允許 `pmset -a disablesleep 0` 與 `1`。管理員的密碼會把規則給目前的使用者，即使他不是管理員。

要移除規則，執行 `sudo rm /etc/sudoers.d/zyx`。

## 其他

給 AI agent 的結構化資訊與開發說明在[英文版](README.md#for-ai-agents)。

## 授權

[MIT](LICENSE)
