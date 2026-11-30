<div align="center">

<h1>zyx</h1>

<p><strong>A Dynamic Island in the MacBook notch, and its iPhone app.</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/app/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/app/actions)
[![macOS](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple)](#)
[![License](https://img.shields.io/github/license/zyx-tw/app?style=flat-square)](LICENSE)

**English** | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

</div>

zyx turns the notch into a Dynamic Island for your Claude Code sessions and a few Mac tools. The same app on the iPhone drives those sessions from anywhere on your tailnet.

## Features

- **List Claude Code sessions** in the notch: each session gets a pixel character, its status and the time in that status. A click opens its tmux tab.
- **Drive sessions from the iPhone**: read a conversation, send a message with photos or files, and answer a dialog with one tap. A Live Activity shows the sessions on the Lock Screen.
- **Keep the Mac awake** with the lid closed: the Dopamine switch runs `pmset -a disablesleep 1`.
- **Host the desktop daemon** of [stick](https://github.com/zyx1121/stick), so agents can see and drive this Mac. Ctrl+Option+F12 pauses it.
- **Plan trips** on the iPhone with [trip.zyx.tw](https://trip.zyx.tw). The share sheet sends a post to a trip's inbox.

## Quick start

```sh
git clone https://github.com/zyx-tw/app && cd app
scripts/install.sh
```

The island appears on the notch. Point at it and it grows to list the sessions. zyx adds itself to Login Items the first time it starts.

## Usage

- **Notices**: install `scripts/claude-stop-hook.sh` as a `Stop` hook in `~/.claude/settings.json`. The island then shows a notice when a session finishes a turn.
- **New session**: click the island, then New session. A new tmux tab opens with Claude Code.
- **iPhone**: connect the iPhone and run `iOS/dev.sh`. It builds, signs and installs the app.
- **Live Activity**: put Apple's push key in `~/Library/Application Support/zyx/` as `apns.p8` and `apns.json`. Without them the Mac sends no pushes.

## How it works

- **Sessions**: the island reads `~/.claude/sessions/<pid>.json` each second and names each session by its tmux tab title.
- **Remote**: the Mac serves HTTP on its tailnet address, port 9878. It answers only your own iOS devices (`tailscale whois`) that carry its token.
- **Dopamine**: zyx reads `SleepDisabled` from `pmset -g` each time the tools open, and sets it with `sudo -n /usr/bin/pmset`.
- **Sudoers rule**: the first switch asks for the admin password once. zyx then installs `/etc/sudoers.d/zyx`, which allows only `pmset -a disablesleep 0` and `1`. An admin's password grants the rule to the current user, even a user who is not an admin.

To remove the rule, run `sudo rm /etc/sudoers.d/zyx`.

## For AI agents

Facts for coding agents and LLM tools. The rules for changing the code are in [AGENTS.md](AGENTS.md).

- **Summary**: macOS app in the notch that lists Claude Code sessions in tmux. Its iPhone app drives them over the tailnet. It also has a `pmset disablesleep` switch and stick's desktop daemon.
- **Type**: app
- **Interfaces**: the notch island, the `zyx://done` URL scheme, HTTP on the tailnet address port 9878 (remote), HTTP on `127.0.0.1:9877` (stickd)
- **Install**: `scripts/install.sh` (macOS), `iOS/dev.sh` (iPhone)
- **Run**: `open /Applications/zyx.app`
- **Verify**: `swift test`
- **Config**: `~/Library/Application Support/zyx/apns.json` (Live Activity push key id and team id)
- **Secrets**: `~/Library/Application Support/zyx/remote-token` (remote), `~/Library/Application Support/zyx/apns.p8` (Apple push key), `~/Library/Application Support/stick/token` (stickd). The admin password goes to the macOS prompt only.
- **Limits**: macOS 14 or later on a Mac with a notch, iOS 26 or later. The remote answers only on the tailnet. Dopamine has no battery or heat guard.

## Development

```sh
swift test
scripts/dev-run.sh
```

CI runs the tests, a universal macOS build and an unsigned iOS simulator build.

## License

[MIT](LICENSE)
