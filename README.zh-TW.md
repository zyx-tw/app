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
- **讓 agent 操作 Mac**：Kilo.app 內含 [stick](https://github.com/zyx1121/stick) 的桌面 daemon。Ctrl+Option+F12 暫停。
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
scripts/zyx.sh install
```

Kilo.app 打開後顯示主機上的分頁。第 1 次啟動時，它會把自己加進登入項目。

### 更新

兩邊都從同一個 commit 更新：

1. 在主機上跑 `git pull`，再跑 `scripts/kilo-install.sh`。它會重啟 kilod，開著的分頁會回來。
2. 在 Mac 上跑 `git pull`，再跑 `scripts/zyx.sh install`。
3. 查看正在跑的版本：主機上跑 `kilod --version`，Mac 上點 Kilo > About Kilo。

兩邊都回答版本、git commit 與建置時間。About Kilo 也顯示它連到的 kilod。commit 結尾是 `-dirty` 的，表示建置時有還沒 commit 的改動。

### 版本

Kilo.app 與 kilod 之間用一套協定溝通，編號從 `v1` 起。已知會讓舊版 Kilo.app 或 kilod 壞掉的改動，會把編號加 1。

- **同一個 commit**：有測過。兩邊一起更新。
- **不同 commit、同一個協定**：應該能用，但沒測過。About Kilo 會註明。
- **不同協定**：已知會壞。Kilo.app 啟動時通知 1 次，About Kilo 也會寫，並指出哪一邊太舊。
- **加協定編號之前建的 kilod**：當作 `v1`。

### 沒有 Developer ID 的安裝

`scripts/zyx.sh install` 需要我們的 Developer ID 憑證，我們也不發布簽好的版本。沒有憑證時，從原始碼建置並用 ad hoc 簽章：

```sh
scripts/zyx.sh install --ad-hoc
```

- **權限**：macOS 把每個 ad hoc 版本都當成新 app。每次更新後，stick 第 1 次用到時，系統會再問一次螢幕錄製與輔助使用。
- **舊的授權**：系統設定可能仍顯示已開，但已經對不上。每次更新後跑 `tccutil reset ScreenCapture tw.zyx.app` 與 `tccutil reset Accessibility tw.zyx.app` 清掉。
- **防呆**：ad hoc 版本不會蓋掉用 Developer ID 簽的 Kilo.app。要換，先自己刪掉那一份。
- **原地執行**：`scripts/zyx.sh run --ad-hoc` 只建置並啟動，不安裝。

## 使用

- **主機**：Kilo.app 跟著 ssh alias `kilo`。設定 `ZYX_KILO_HOST` 可以改跟別台。
- **分頁在上方**：檢視 > Tabs on Top 把分頁排成視窗頂端下的一列，取代側欄。
- **開關**：Stick 和 Dopamine 在 kilo 選單和 Dock 選單裡。打勾代表開著。
- **iPhone**：接上 iPhone，執行 `iOS/dev.sh`（kilo）、`SCHEME=Zyx iOS/dev.sh`（zyx）或 `SCHEME=Trip iOS/dev.sh`（trip）。

## 運作方式

- **kilod**：主機上的 systemd 服務。每個開著的分頁跑 1 個 `stream-json` 的 `claude -p`，分頁存在 `/var/lib/kilo/tabs.json`。
- **Mac**：Kilo.app 用 `ssh -W` 連到 kilod 的 Unix socket，主機上不跑任何 client 程式。
- **iPhone**：kilod 在主機的 tailnet 位址上提供 HTTP。只回應你自己、帶著 token 的 iOS 裝置（`tailscale whois`）。
- **Sudoers 規則**：第 1 次切換 Dopamine 會問 1 次管理員密碼。kilo 接著安裝 `/etc/sudoers.d/zyx`，只允許 `pmset -a disablesleep 0` 和 `1`。

要移除規則，執行 `sudo rm /etc/sudoers.d/zyx`。

## 權限

### 模式

主機決定每個分頁的 Claude Code 用哪個 permission mode 啟動：kilod 環境變數 `KILO_PERMISSION_MODE`，例如在 `kilo.service` 的 drop-in 寫 `Environment=KILO_PERMISSION_MODE=auto`。

- **沒設**：`bypassPermissions`，跟以前一樣。
- **可用值**：Claude Code 文件列的模式：`default`(或 `manual`)、`acceptEdits`、`plan`、`auto`、`dontAsk`、`bypassPermissions`。
- **不認得的值**：kilod 不啟動，log 寫原因。不會退回別的模式。
- **何時生效**：kilod 啟動時讀。重啟 kilod 後，分頁再啟動時套用；開著的分頁到那時才換。
- **看得到**：Kilo.app 的 `/permissions` 顯示每個分頁的模式。
- **提問**：`bypassPermissions` 以外的模式，Claude Code 的每個提問都等你回答，kilod 不代答。

### Bypassed

`bypassPermissions` 模式下 Claude Code 仍會問幾種事，由 kilod 代答。settings 的規則在分頁裡的效果：

- **deny**：擋下呼叫。Claude Code 在 kilod 看到之前就套用。
- **ask**：呼叫等你在 Kilo.app 或 iPhone 按允許或拒絕。kilod 不代答。
- **allow**：沒有作用，因為每個呼叫本來就放行。

kilod 自己代答的：

- **`Bash` 與 `SendMessage` 的安全檢查**：Claude Code 看不懂的 `rm`、傳給另一個 session 的訊息。kilod 放行，每次記一行 log(`allowed ... tool=... reason=...`，不記輸入)。
- **ask 規則優先**：只要有 `ask` 規則指名 `Bash`，`Bash` 的安全檢查也一律等你。Claude Code 的 hook 不說為什麼問，kilod 分不出兩者。
- **讀不了的 settings**：每個請求都等你。
- **其他工具**：其他工具的權限請求一律等你。

kilod 讀 `ask` 規則的位置：managed settings、`~/.claude/settings.json`、帳號的 `settings.json`，以及工作資料夾與每一層上層的 `.claude/settings.json`、`.claude/settings.local.json`。

## For AI agents

給 AI agent 的結構化資訊與開發說明在[英文版](README.md#for-ai-agents)。

## 授權

[MIT](LICENSE)
