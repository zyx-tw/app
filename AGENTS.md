# AGENTS.md

## Layout

- `Sources/ZyxKit/Dopamine.swift`: reads and sets `pmset disablesleep`, and installs the sudoers rule.
- `Sources/Zyx/main.swift`: the app delegate and `DopamineModel`. zyx has no menu bar item; it lives in the island.
- `Sources/Zyx/Island.swift`: zyx itself, a Dynamic Island on the notch, one borderless panel per notched screen at `.statusBar + 8` (at the status bar level, macOS 27 draws its own notch layer over it). It grows on hover with a spring and a haptic and lists the running Claude Code sessions (from `~/.claude/sessions/<pid>.json`, named by their tmux tab titles): each is a Bean in its own color and outfit, with its status and how long it has held it, sessions waiting for the person first, and a click brings its tmux tab forward; a click opens the tools, one row each (a whole row is the switch, blue circle when on), and Quit. The first row, New session, opens a tab in the attached tmux session, types `claude; exit` there so the shell's alias applies and the tab closes when Claude Code ends, and brings Ghostty forward; the island lists it once Claude Code writes its session file. It shows a notice when a Claude Code session finishes a turn or starts waiting for the person (`status` `waiting` in its session file), and which agent drives the Mac while stickd runs an action (`Peer` finds the session from the request's TCP port); a click on the notice selects that tmux pane and brings Ghostty forward. The panel is sized once; only its SwiftUI content animates.
- `Sources/Zyx/IslandRows.swift`, `TerminalApp.swift`: the island's rows (notices, sessions, tools), its outline and Bean's view; and the terminal app (Ghostty) that the island brings forward.
- `Sources/RemoteHost/`: the remote without its listener, the same on the Mac and on Linux. `Server.swift` holds the gate and every route; `Terminal.swift` drives tmux; `Account.swift` reads models and usage; `Proc.swift` reads a process from `sysctl` on the Mac and `/proc` on Linux. It lists the sessions of every account on the host: `~/.claude/sessions` and each `~/.claude-<name>/sessions` that `claude-as` keeps.
- `Sources/zyx-remote/`: the remote on a Linux host (kilo, VM 108): the same routes as the Mac, through plain sockets bound to `tailscale0`, as the systemd service in `scripts/zyx-remote.service` (it restarts with tailscaled, since a new `tailscale0` leaves the old socket deaf). It takes no push tokens (`POST /push` answers 404). A new tab types `$ZYX_CLAUDE; exit` (`claude-as claude` on kilo). Build on kilo with `swift build -c release --product zyx-remote` and install to `~/.local/bin/zyx-remote`.
- `Sources/ZyxKit/Notch.swift`, `Agents.swift`, `Wardrobe.swift`, `Notice.swift`: the notch geometry, the session files, Bean (the island's own pixel character) with its accessories and per-session look, and the `zyx://done` URL the hook sends.
- `Sources/Stickd/Stickd.swift`: stick's macOS desktop daemon, vendored from `zyx1121/stick` `macos/stickd.swift` (commit `1e5bfec`) and built in Swift 5 language mode. zyx starts it at launch: HTTP on `127.0.0.1:9877`, every request needs the `X-Fw-Token` header from `~/Library/Application Support/stick/token`. The island peeks while an agent acts, and the Stick row pauses it (the same switch as Ctrl+Option+F12). Do not also run stick's LaunchAgent `tw.zyx.stick`: both bind port 9877.
- `Sources/Zyx/Remote.swift`: the Mac's listener for the phone's remote (the routes are `RemoteHost/Server.swift`'s), an HTTP server zyx starts at launch on the Mac's tailnet address, port 9878, never on the LAN or loopback. `GET /sessions` lists the Claude Code sessions, `GET /sessions/<id>/messages` reads one's conversation, `POST /sessions/<id>/messages` pastes `{"text"}` into its tmux pane and presses Return, `POST /sessions` opens a new one. `GET /commands` lists the slash commands Claude Code would offer (`ZyxKit/Commands.swift`: names and one line each, read from plain files inside `~/.claude`). `GET /sessions/<id>/images/<row>` returns a picture a conversation row shows. `POST /sessions/<id>/files` keeps an uploaded JPEG, PNG, PDF or plain text file (8 MB at most) in `~/Library/Caches/zyx/remote-uploads` under a name the Mac makes up, and a message may list such names in `files`: each path is pasted alone before the words. The names given out, with each file's device, inode and size, are kept in `issued.json` there, so a name survives a restart and stops working once the file there is another one. Each piece of a message, and each key, goes in one tmux `if-shell -F` that types only while the pane is in no tmux mode, still runs the program it ran at the start, and (for a paste) takes bracketed paste. A message that stops after some pieces answers 409 with `RemotePartial` (how many files, and whether the words, reached the input), and the phone clears just that part instead of sending it twice. The guard also refuses a pane with input turned off or with synchronized panes. `GET /sessions/<id>/screen` returns what the pane shows, and `POST /sessions/<id>/keys` presses one key from the fixed `RemoteKey` set, which is how a dialog or a picker is answered: a digit only while the session waits on a dialog, and a key that can agree (or Escape while a dialog is up) only with the mark of the screen the phone showed. The chat reads such a dialog with `RemoteDialog` (the list under Claude Code's arrow at the bottom of the pane) and answers it with one tap; a question with boxes to tick takes a tap per box (its digit) and 下一步 (Right) to the page that submits. It is a remote shell: a caller must be the owner's own untagged iOS device on the tailnet (`tailscale whois`; the OS there is what the device says of itself, so the check that counts is the owner and no tag) and carry the token in `~/Library/Application Support/zyx/remote-token`. `POST /push` takes the phone's Live Activity tokens (`RemotePushTokens`, hex only). The logic without sockets is in `ZyxKit/Remote.swift` and `ZyxKit/Transcript.swift`, with tests.
- `Sources/Zyx/Push.swift`: keeps the phone's Live Activity in step with the sessions the island reads each second, through Apple's push service (`ZyxKit/APNs.swift`: the signed token, the payloads, and `ActivityFeed`, which decides when to start, update, alert and end). It needs Apple's key in `~/Library/Application Support/zyx/`: `apns.p8`, and `apns.json` with `{"key": "<key id>", "team": "<team id>"}`; without them it sends nothing. The phone's tokens are kept in `push.json` there. A push leaves the tailnet, so it carries tab titles and states only. On the Lock Screen every session is listed, waiting first, the one that just finished marked Done; the Dynamic Island shows that one alone, its title on the left and its state on the right, until it moves on.
- `Sources/Desk/`: Desk, zyx's window onto Claude Code sessions that run on another machine (`ZYX_DESK_HOST`, `sandbox` by default; folder `ZYX_DESK_DIR`, `~` by default), one tab each, macOS 26 and later. A library target: zyx opens it from the island's Desk row, or when zyx is opened again, and the window brings the Dock icon and its own menu bar; closing it hides it and the sessions go on, Quit zyx stops them. Each session is `claude -p` in `stream-json` over ssh (`Session.swift`); Claude Code's terminal-only slash commands are panels Desk draws from its control requests (`Panels.swift`, `Plugins.swift`, the table in `ZyxKit/DeskCommands.swift`). Pictures go in the message; other files are copied to `~/.cache/desk/uploads` on the host, which the session may read. It notifies when a tab it does not show finishes or asks, reopens the last tabs (`desk.tabs` in zyx's defaults), and finds in the conversation with ⌘F. Captures set `ZYX_OPEN_DESK=1`, and `ZYX_DESK_PROMPT`, `ZYX_DESK_ATTACH`, `ZYX_DESK_FIND` or `ZYX_DESK_RESUME`, which also keep the saved tabs as they are.
- `scripts/claude-stop-hook.sh`: the Claude Code Stop hook that sends `zyx://done?pane=…&title=…&message=…&active=…` with `open -g`. Install it under `Stop` in `~/.claude/settings.json`.
- `Resources/`: `Info.plist`, `Logo.svg`, and `AppIcon.icon`, the brand's Icon Composer icon (a light star on #111111), shared by both platforms. `scripts/bundle.sh` compiles it with `actool` into `Assets.car` (macOS 26 and later, no gray frame) and `AppIcon.icns` (earlier versions).
- `iOS/`: the iPhone app, also bundle `tw.zyx.app`. `ZyxApp.swift` picks the service to open with `ZyxKit/Launch.swift`: the only allowed service opens directly, else the last one used, else a picker. `project.yml` is the xcodegen spec; `dev.sh` writes `Secrets.xcconfig`, builds into `~/Library/Caches/zyx-ios-build`, and installs on the iPhone.
- `Remote/`: the remote service's SwiftUI screens, iOS only: `RemoteScreen` lists the Mac's Claude Code sessions with a "+" for a new one, `ChatScreen` shows one's conversation and sends it a message with photos or files, and its menu runs `/model`, `/effort` and `/usage` and opens the terminal sheet (the pane's text and a few keys), `Composer` holds the message field and its attachments, `Picture` a conversation's pictures and the full screen view, `TerminalSheet` the terminal sheet and the dialog card. `RemoteAPI` talks to one machine's remote over plain TCP (URLSession refuses HTTP to an address; the tailnet encrypts it). The list asks every machine in `RemoteMachines` (Info.plist: the MacBook, and kilo) at once, marks each row with its machine, and "+" asks which machine opens the new session. Each address and token come from `dev.sh` through `Secrets.xcconfig` (`REMOTE_*` for the Mac, `KILO_*` for kilo); a machine without them is left out. Only the MacBook takes the Live Activity's tokens. `-remoteSample YES` in a debug build shows made-up sessions, for the simulator, which cannot reach the tailnet.
- `Widgets/`: the phone's Live Activity of the Mac's sessions, in the Dynamic Island and on the Lock Screen. `Remote/SessionsAttributes.swift` is its type, `Remote/LiveActivity.swift` hands the Mac each token iOS gives. A tap opens `zyx://remote?session=<title>`, and the app opens the conversation of the session with that title. `-remoteSample YES` starts one with made-up sessions, for the simulator.
- `Design/`: what every service on the phone shares: `Space`, `Corner` and `Control` tokens, the floating glass card (`glassCard()`, `.card`), and the round icon button (`RoundButton`, `roundButton(filled:)`). A screen takes its spaces, corners and buttons from here.
- `Account/`: the trip.zyx.tw sign-in (PKCE), kept in a keychain group the app and the share extension both read.
- `Share/`: the share extension, the share sheet's "zyx": one tap sends a post to a trip's inbox on trip.zyx.tw.
- `Trip/`: the trip service's SwiftUI screens and its client for trip.zyx.tw, iOS only for now (it uses UIKit). A card lets the person save a co-traveler's place too, put a saved place on a day for themselves, and move or take off a place they alone go to.
- `TripApp/`: the trip on its own, bundle `tw.zyx.trip`, for the people on a trip: sign in, then the trip's map. No remote and no read-only token.
- `scripts/notarize.sh`: notarizes and staples the app with the notarytool keychain profile `zyx-notary`; `scripts/install.sh` runs it and skips it when the profile is missing.

## Rules

- Read `DESIGN.md` before changing any screen, on the Mac or the phone, and check the change against it with a screenshot before calling it done. A correction about how something looks becomes a rule there in the same change.

- The remote takes a session id from a request and nothing else: never a pane, a path or a command. The one exception is `POST /push`, whose tokens only ever go to Apple. A file is named by the name the Mac gave it, a key by a `RemoteKey` case. Changes to `Remote.swift`, `RemoteHost/Server.swift`, `zyx-remote` or `RemoteGate` need a dual review.
- Read the system setting every time the island opens its tools. Never cache tool state in the app.
- The sudoers rule allows exactly `/usr/bin/pmset -a disablesleep 0` and `1`. Never widen it.
- Check every sudoers file with `visudo -cf` before it lands in `/etc/sudoers.d`.
- `iOS/project.yml` lists each `Sources/ZyxKit` file the phone uses. CI builds the iOS app unsigned for the simulator, so a file missing there fails CI. `iOS/dev.sh` is still the check on a real iPhone.
- Build, test and run on the MacBook. Keep `.build` a symlink outside iCloud: its extended attributes break code signing.
- A new tool is one more row in the island's tools. Keep its logic in `ZyxKit` with tests.

## Verify

```sh
swift test
scripts/dev-run.sh
```

Click the island, switch Dopamine, then check `pmset -g | grep SleepDisabled`.

Click the island, then New session: a new tmux tab opens with Claude Code, and the island lists it.

For the island, move the cursor onto the notch: it grows and lists the sessions, each with its own Bean. Then send a notice for a tmux pane that is not on screen, and click it:

```sh
printf '%s' '{"last_assistant_message":"Done.","background_tasks":[]}' | TMUX_PANE=%18 scripts/claude-stop-hook.sh
```

For Stick, run a command through the daemon and watch the island peek, then press Ctrl+Option+F12 and check that `status` says `paused yes`:

```sh
curl -s -X POST -H "X-Fw-Token: $(cat ~/Library/Application\ Support/stick/token)" --data status http://127.0.0.1:9877/run
```

For the remote, open the remote service in the iPhone app with Tailscale on: the sessions list, a conversation opens, and a message sent from the phone appears in the tmux pane. From any other tailnet device every request answers 403, with or without the token.

For Desk, click the island, then Desk: the window opens with the last tabs. Send a message with a screenshot pasted, then close the window and wait for the notice.

A dev build answers `zyx://` only after `lsregister -f .build/dist/zyx.app`.

## Commits

Conventional Commits.
