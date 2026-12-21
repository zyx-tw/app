<div align="center">

<h1>app</h1>

<p><strong>kilo and trip: the Apple apps of zyx.tw, in one repo.</strong></p>

[![CI](https://img.shields.io/github/actions/workflow/status/zyx-tw/app/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/zyx-tw/app/actions)
[![macOS](https://img.shields.io/badge/macOS-26%2B-000000?style=flat-square&logo=apple)](#)
[![License](https://img.shields.io/github/license/zyx-tw/app?style=flat-square)](LICENSE)

**English** | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

</div>

This repo holds 2 products. kilo shows the Claude Code sessions that run all day on a Linux host, on the Mac and on the iPhone. trip is the iPhone app of [trip.zyx.tw](https://trip.zyx.tw).

## Features

- **Follow Claude Code or Codex sessions** from the Mac and the iPhone: kilod on the host keeps the sessions, and every client shows the same tabs.
- **Use Claude Code's slash commands** as panels on the Mac: `/model`, `/effort`, `/usage`, `/mcp`, `/resume` and more.
- **Let agents drive the Mac**: Kilo.app hosts the desktop daemon of [stick](https://github.com/zyx1121/stick). Ctrl+Option+F12 pauses it.
- **Keep the Mac awake** with the lid closed: the Dopamine switch runs `pmset -a disablesleep 1`.
- **Talk to Kilo** on the iPhone: the zyx app opens straight into one conversation that kilod keeps.
- **Plan trips** on the iPhone: the trip app shows a trip's map, and the share sheet sends a post to a trip's inbox.

## Quick start

On the Linux host (once, then after each change to kilod):

```sh
scripts/kilo-install.sh
```

On the Mac:

```sh
scripts/zyx.sh install
```

Kilo.app opens with the host's tabs. It adds itself to Login Items the first time it starts.

### Update

Update both sides from the same commit:

1. On the host, run `git pull`, then `scripts/kilo-install.sh`. It restarts kilod, and the open tabs come back.
2. On the Mac, run `git pull`, then `scripts/zyx.sh install`.
3. Check what runs: `kilod --version` on the host, and Kilo > About Kilo on the Mac.

Each answers its version, git commit and build time. About Kilo shows the kilod it talks to as well. A commit that ends in `-dirty` was built with changes not yet committed.

### Versions

Kilo.app and kilod talk over one wire, numbered `v1` and on. A change that is known to break an older Kilo.app or kilod raises the number.

- **Same commit**: tested. Update both sides together.
- **Other commits, same wire**: expected to work, but not tested. About Kilo says so.
- **Another wire**: known to break. Kilo.app tells you once at launch and in About Kilo, and names the side that is too old.
- **A kilod built before the wire number**: it speaks `v1`.

### Install without a Developer ID

`scripts/zyx.sh install` needs our Developer ID certificate, and we do not publish signed builds. To build from source without it, sign ad hoc:

```sh
scripts/zyx.sh install --ad-hoc
```

- **Permissions**: macOS sees each ad hoc build as a new app. After every update it asks again for Screen Recording and Accessibility, the first time stick uses them.
- **Old grants**: System Settings may still show them as on, though they no longer match. Clear them after each update with `tccutil reset ScreenCapture tw.zyx.app` and `tccutil reset Accessibility tw.zyx.app`.
- **Guard**: an ad hoc build never replaces a Kilo.app signed with Developer ID. Remove that one first to switch.
- **Run in place**: `scripts/zyx.sh run --ad-hoc` builds and starts it without installing.

## Usage

- **Host**: Kilo.app follows the ssh alias `kilo`. Set `ZYX_KILO_HOST` to follow another one.
- **Tabs on top**: View > Tabs on Top puts the tabs in one row under the window's top bar instead of the sidebar.
- **Switches**: Stick and Dopamine are in the zyx menu and the Dock menu. A check shows the switch is on.
- **iPhone**: connect the iPhone and run `iOS/dev.sh` (kilo), `SCHEME=Zyx iOS/dev.sh` (zyx) or `SCHEME=Trip iOS/dev.sh` (trip).

## How it works

- **kilod** runs as a systemd service on the host and starts one `kilo-tui` per open tab. Each `kilo-tui` runs Claude Code in tmux by default or `codex app-server` for tabs opened with `engine: codex`. kilod saves the tabs in `/var/lib/kilo/tabs.json`.
- **Mac**: Kilo.app reaches kilod's Unix socket with `ssh -W`, so nothing of the client runs on the host.
- **iPhone**: kilod serves HTTP on the host's tailnet address. It answers only your own iOS devices (`tailscale whois`) that carry its token.
- **Sudoers rule**: the first Dopamine switch asks for the admin password once. kilo then installs `/etc/sudoers.d/zyx`, which allows only `pmset -a disablesleep 0` and `1`.

To remove the rule, run `sudo rm /etc/sudoers.d/zyx`.

## Permissions

### Mode

The host sets the permission mode every tab's Claude Code starts in: `KILO_PERMISSION_MODE` in kilod's environment, for example a drop-in for `kilo.service` with `Environment=KILO_PERMISSION_MODE=auto`.

- **Unset**: `bypassPermissions`, as before.
- **Values**: the modes Claude Code documents: `default` (or `manual`), `acceptEdits`, `plan`, `auto`, `dontAsk`, `bypassPermissions`.
- **Unknown value**: kilod does not start, and its log says why. It never falls back to another mode.
- **When**: kilod reads it at start. A restart of kilod applies it to tabs as they start again; open tabs keep their mode until then.
- **Seen**: Kilo.app shows each tab's mode in `/permissions`.
- **Questions**: in any mode but `bypassPermissions`, every question Claude Code asks waits for you. kilod answers nothing itself.

### Bypassed

In `bypassPermissions`, Claude Code still asks in that mode for a few things, and kilod answers those questions for it. What your settings rules do in a tab:

- **deny**: blocks the call. Claude Code applies it before kilod sees anything.
- **ask**: the call waits for you, in Kilo.app or on the iPhone, with Allow and Deny. kilod never answers it.
- **allow**: changes nothing, since every call is already allowed.

What kilod answers by itself:

- **Safety checks on `Bash` and `SendMessage`**: Claude Code asks about a `rm` it cannot follow or a message to another session. kilod allows these, and logs one line each (`allowed ... tool=... reason=...`, never the input).
- **An ask rule wins**: when any `ask` rule names `Bash`, every `Bash` safety check waits for you too. Claude Code's hook does not say why it asks, so kilod cannot tell the two apart.
- **Settings it cannot read**: every request waits for you.
- **Other tools**: a permission request for any other tool waits for you.

kilod reads `ask` rules from the managed settings, `~/.claude/settings.json`, the account's `settings.json`, and `.claude/settings.json` and `.claude/settings.local.json` in the working folder and every folder above it.

## For AI agents

Facts for coding agents and LLM tools. The rules for changing the code are in [AGENTS.md](AGENTS.md).

- **Summary**: kilo (kilod on a Linux host, Kilo.app on the Mac, the zyx iPhone app) shows Claude Code sessions that run on the host. trip is the iPhone app of trip.zyx.tw.
- **Type**: app
- **Interfaces**: kilod's Unix socket `/run/kilo/kilo.sock` (Mac, over `ssh -W`), HTTP on the host's tailnet address (iPhone), HTTP on `127.0.0.1:9877` (stickd in Kilo.app)
- **Install**: `scripts/kilo-install.sh` (host), `scripts/zyx.sh install` (Mac), `iOS/dev.sh` (iPhone)
- **Run**: `systemctl status kilo` (host), `open /Applications/Kilo.app` (Mac)
- **Verify**: `swift test` (Mac), `scripts/kilod-check.sh` (host)
- **Config**: `ZYX_KILO_HOST` (the ssh alias Kilo.app follows)
- **Secrets**: `~/.local/share/zyx/remote-token` on the host (iPhone), `~/Library/Application Support/stick/token` (stickd). The admin password goes to the macOS prompt only.
- **Limits**: macOS 26 or later, iOS 26 or later. The iPhone reaches kilod only on the tailnet. Dopamine has no battery or heat guard.

## Development

```sh
swift test
scripts/zyx.sh run
```

CI runs the tests, builds Kilo.app and kilod (on Linux), and builds both iPhone apps unsigned for the simulator.

## License

[MIT](LICENSE)
