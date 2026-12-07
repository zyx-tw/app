# AGENTS.md

This repo holds 2 products: **kilo** and **trip**. Each folder below belongs to one of them, or to the shared code.

## Where the work happens

| What | Host | Where |
|------|------|-------|
| Edit, commit, PR | kilo (VM 108) or the MacBook | kilo: `~/src/zyx-tw/app`, one `git worktree` per branch beside it (`~/src/zyx-tw/app-<topic>`). MacBook: `~/Library/Caches/zyx-worktrees/<topic>`, outside iCloud |
| kilod: build, run, check | kilo | `scripts/kilo-install.sh`, `scripts/kilod-check.sh` |
| kilo.app, `swift test`, the iPhone apps | MacBook (Xcode) | a worktree under `~/Library/Caches/zyx-worktrees/` |

- Keep `.build` and Xcode's build folders outside iCloud: its extended attributes break code signing.
- Several sessions share these clones. Make a new worktree for a new branch; do not reset or check out over another session's changes.
- Over ssh the MacBook's keychain is locked, so `codesign` fails with `errSecInternalComponent`. Run `scripts/kilo.sh install` in the logged-in session: a one-shot LaunchAgent in `gui/$(id -u)` works, as do Terminal and stick.
- PRs go to `main`. CI must pass, then squash-merge.

## kilo

kilo shows the Claude Code sessions that run on kilo (VM 108). kilod owns them; kilo.app on the Mac and the kilo iPhone app only show them.

- `Sources/kilod/`: kilod, run by systemd as `kilo.service` (`scripts/kilo.service`; `scripts/kilo-install.sh` builds it on kilo, installs `~/.local/bin/kilod` and `~/.local/bin/claude-as`, and restarts the service). It serves the phone's routes through plain sockets bound to `tailscale0` (it restarts with tailscaled, since a new `tailscale0` leaves the old socket deaf) and a Unix socket for the Mac (`Socket.swift`). It takes no arguments and holds a lock in its state folder, so a second kilod leaves at once.
- `Sources/RemoteHost/`: what each request may do. `Server.swift` holds the gate and every route; `Headless.swift` the sessions and tabs; `Account.swift` reads models and usage; `Proc.swift` reads a process from `/proc`; `Terminal.swift` drives tmux. It lists the sessions of every account on the host: `~/.claude/sessions` and each `~/.claude-<name>/sessions` that `claude-as` keeps.
- `Sources/RemoteHost/Headless.swift`: one `claude -p` in `stream-json` per open tab, started when it is first needed, each in its own process group. The tabs, in order, are `tabs.json` in systemd's `StateDirectory` (`/var/lib/kilo`), beside `picked.json` (what each conversation wants: model, effort, plugins, and a fallback model while its own is out of credits; each change reads the file first and writes back only that conversation's entry, so a hand edit stays) and `policy.json` (the model and effort a new home conversation starts with, the fallback model, and how long before the wanted model is tried again; socket `{"models": …}` reads and writes it, and sets every open tab at once). A turn answered with Claude Code's own "requires usage credits" falls back to the fallback model and sends the same words again; a message after `retry` seconds tries the wanted model first. They are the one list every client shows. Only kilod opens a tab (a new conversation, or one from `history`) or closes one: closing stops the tab's whole process group, Claude Code and its MCP servers, and lets every client following it go with `zyx_detached` `closed`. A rewind restarts the tab's run with `--resume-session-at` the message before the one withdrawn, in the same session.
- The socket is `/run/kilo/kilo.sock` (systemd's `RuntimeDirectory`, mode 0700), which drops a caller of another user. A Mac reaches it with `ssh -W /run/kilo/kilo.sock kilo`, so sshd carries the connection and nothing of the client runs on kilo. The first line says what the client came for: `{"watch": true}` hears the tabs as `kilo_tabs` now and on every change; `{"attach": "<id>"}` follows an open tab in `stream-json`; `{"create": true}`, `{"open": "<id>"}`, `{"close": "<id>"}`, `{"rewind": "<id>", "at": "<uuid>"}` and `{"history": true}` get one answer. `{"screen": "<id>"}` and `{"answer": "<id>", "seen": "<mark>", "answers": [...]}` are the phone's `GET /screen` and `POST /answer`, for a check on kilo itself. kilod logs one line for each answer and key the phone sends (`answer tab=<id> taken|refused`, never what was typed). For an attached client kilod stays the owner: it answers the client's `initialize` from its own, gives each client's control requests an id of their own, passes a question's first answer and tells the others with `control_cancel_request`, and treats the end of a client's input as that client leaving. A client that stops reading is dropped.
- `scripts/claude-as`: runs Claude Code as one of the host's accounts (`~/.claude-<name>`, the shared settings linked in). Before it starts, the account takes the newest MCP sign-in of each server that any account holds; only `mcpOAuth` changes.
- `Sources/Kilo/`: kilo.app on the Mac (`scripts/kilo.sh`, bundle `tw.zyx.kilo`). It shows kilod's tabs through Desk, starts stickd, and holds the Stick and Dopamine switches in the kilo menu and the Dock menu. It opens at login, since stickd lives in its process.
- `Sources/Desk/`: the window, one tab per session. Claude Code's terminal-only slash commands are panels drawn from its control requests (`Panels.swift`, `Plugins.swift`, the table in `ZyxKit/DeskCommands.swift`). Pictures go in the message; other files are copied to `~/.cache/desk/uploads` on the host. Captures set `ZYX_OPEN_DESK=1`, and `ZYX_DESK_ATTACH`, `ZYX_DESK_FIND` or `ZYX_DESK_RESUME`.
- `Sources/Stickd/Stickd.swift`: stick's macOS desktop daemon, vendored from `zyx1121/stick` `macos/stickd.swift` (commit `1e5bfec`), built in Swift 5 language mode. HTTP on `127.0.0.1:9877`; every request needs the `X-Fw-Token` header from `~/Library/Application Support/stick/token`. Screen Recording and Accessibility are granted to kilo.app, signed with Developer ID so the grants survive a rebuild. Do not also run stick's LaunchAgent `tw.zyx.stick`: both bind port 9877.
- `Sources/ZyxKit/Dopamine.swift`: reads and sets `pmset disablesleep`, and installs the sudoers rule.
- `Sources/kilod/Push.swift`: the Live Activity and the zyx app's notifications. kilod takes the phones' tokens on `POST /push` and sends the sessions' titles and states through Apple's push service (HTTP/2 through `curl`), signed with the key in its state folder: `apns.p8`, and `apns.json` with `{"key", "team"}`. Without them it sends nothing. The zyx app's device token comes alone (`alert`) and is kept beside the Live Activity's; Apple's 410 or `BadDeviceToken` drops it. Each message Kilo leaves in the home conversation (`Headless.homeSaid`: the words a turn there ends with; in a turn the person did not begin, only words Kilo marked for them) goes to the zyx app as a notification titled Kilo, its start in plain words (`APNs.excerpt`), so those words leave the tailnet. A question home waits on the person for (`AskUserQuestion`, `ExitPlanMode`) is a notification too, once per tool call, the moment it is asked: the question's header and the first sentence of its first question (`Headless.asking`); kilod logs `push: a question in home`, without the question. A form for secrets (`kilo-ask-secret`) is told by its title alone, never a value. `{"notify": "<words>"}` on the socket sends one the same way and answers Apple's status and `apns-id`. `busy.json` there keeps the tabs in the middle of something, so a restart tells them to go on. `unheard.json` keeps each message handed to a conversation's Claude Code until Claude Code sends it back as taken (`isReplay` with the same `uuid`, from `--replay-user-messages`; kilod gives every message a `uuid`): what Claude Code still held in its queue when it stopped is never written to disk by it, so after a restart kilod sends those again, in order, after the note to go on. Slash commands are not kept, so none runs twice.
- `Widgets/`: `KiloWidgets` (`tw.zyx.kilo.widgets`), the Live Activity in the Dynamic Island and on the Lock Screen, a Home Screen widget and a Control Center button for a new session. A tap opens `kilo://remote?session=<title>`.
- The home conversation: `GET /home` (and `{"home": true}` on the socket) answers the one conversation the zyx app opens, with its tab open. kilod decides which it is and keeps its id in `home.json` in its state folder: the same one across a restart, a `/clear` (the id moves with it) and a closed tab (opened again). A new one starts with the model `Headless.homeModel` only when there is none. The request names no conversation. Its run alone is started with `--append-system-prompt-file ~/.claude/home.md` when that file is there (`ZYX_HOME_VOICE` names another): how Kilo speaks in that conversation. The file is the owner's, kept in their dotfiles; it is read at each start of the run, so closing and opening the home tab is enough to hear a change. That run also gets `--system-prompt-snapshot off`: Claude Code otherwise sends a conversation's first system prompt again on every resume, and the file would never reach a conversation begun before it. The price is one rewrite of the prompt cache at each start of that run.
- Questions with nobody to answer: every tab runs with `--permission-mode bypassPermissions`, yet Claude Code still sends a `can_use_tool` for its own safety checks (a `rm` it cannot follow, a message to another session), and no setting turns those off. kilod answers each of them `allow`, with the input as it was, whether or not a client is attached, and logs one line per answer (`allowed <time> tab=<id> tool=<name> reason=<decision_reason_type>`, never the input). It leaves to the person only what is theirs to answer: a request with `requires_user_interaction` (`AskUserQuestion`, `ExitPlanMode`), those 2 tools by name, and a call that matched the owner's own `ask` rule. Those wait in `run.ask` and go to the clients as before.
- Turns the person did not begin: in the home conversation the person sees only what is for them. A turn is the person's when its first record (the one with `turnPromptId`) came from a client (`turnOrigin` `sdk`) with their own words; every other turn is quiet: another session's message, a task's notice, kilod's own (`{"notify_home": "<words>", "from": "<who>"}` on the socket, and the note after a restart, both wrapped in `<kilo-internal>`). A `notify_home` that comes while home waits on the person, or cannot be started, is held in `held.json` in the state folder and sent in order once nothing waits there (checked on every change and every minute): the socket answers `{"ok": true, "queued": true}`, and `{"ok": false}` only when it could not even be kept. A quiet turn shows nothing but Kilo's texts that open with `@Loki` (`Transcript.toPerson`, taken off when shown), is no turn under way on `/home` and in the history's session, and becomes a notification only through such a text at its end. The person speaking in the middle of it makes the rest theirs. This holds for turns begun after `quiet.json` in the state folder, written at the first start that kept it; what Kilo said before stays as it was.
- `scripts/kilo-foreman`: the foreman, run every 5 minutes by the user timer `kilo-foreman.timer` (installed by `scripts/kilo-install.sh`). When a work tab has waited for the person for 2 ticks or went away, it tells the home conversation through `notify_home`; when nothing changed it says nothing. A tab that stops is told by kilod itself, at once: a work tab that was working or waiting on background work and stays idle for `KILO_STOP_SETTLE` seconds (5 by default, so a pause is no stop) is told to home once per stop, with its name, id and the first 400 characters of the words its last turn ended with, through the same queue as `notify_home`. Home's own stops, and any before home exists, are not told. A turn that ends at a usage limit is no stop: kilod looks at the tab again `KILO_LIMIT_RECHECK` seconds later (20 by default), and one still idle under an account at its limit is handled as that limit (moved to a free account, or Limited), with a notice to home, whether or not Claude Code sent a `rate_limit_event`; each step logs a `limit: tab=<id>` line. Its state is `~/.local/state/kilo-foreman/state.json`; news that home did not take goes again on the next tick. When home itself has waited on the person or worked for more than 15 minutes, it pushes the person directly (`{"notify": ...}`) in one sentence, once each time home gets stuck.
- `scripts/kilo-nudge` and `scripts/kilo-mail-watch`: the other triggers that wake home, installed with the foreman. `kilo-nudge.timer` wakes home twice a day (09:30 and 20:30 Asia/Taipei) to look for one thing worth telling the person. `kilo-mail-watch` runs after every satchel sync (the drop-in `satchel-sync.service.d/mail-watch.conf`, and the satchel watch): mail new in an inbox and still unread is told to home as a count and Message-IDs, never a sender, a subject or a body. A mail is told once however many mailboxes hold it (satchel lists it once by its Message-ID); mail the person already read is recorded and never told. It sends `{"notify_home": "<head with {n}>", "gather": "mail", "items": [ids]}`: kilod sends it at once to an idle home, and otherwise gathers it with what of that kind waits in `gathered.json`, each id once, until home is neither working nor waiting on the person. Its state is `~/.local/state/kilo-mail-watch/seen.json`, under a lock so runs go one at a time; the first run only records. `scripts/kilo-mail-watch-check.py` checks it against a fake satchel and a fake socket (CI job `triggers`).
- `ZyxApp/`: the zyx iPhone app, bundle `tw.zyx.app`: one conversation with Kilo. It opens straight into the home conversation (`ChatScreen` with the fixed name Kilo), with no list of sessions, no Live Activity and no widget. `Notifications.swift` asks for permission at the first launch, hands kilod its device token at every launch, shows nothing while the app is in front, and opens the conversation afresh at its end on a tap. Its icon is `ZyxApp/AppIcon.icon`, the zyx mark.
- `KiloApp/` and `Remote/`: the kilo iPhone app. `RemoteScreen` lists the sessions with a "+" for a new one, `ChatScreen` shows a conversation and sends a message with photos or files, `TerminalSheet` holds the dialog card. `RemoteAPI` talks to kilod over plain TCP on the tailnet. The address and token come from `iOS/dev.sh` through `Secrets.xcconfig` (`KILO_*`). `-remoteSample YES` in a debug build shows made-up sessions, for the simulator.

## trip

trip is the iPhone app of trip.zyx.tw, for the people on a trip.

- `TripApp/`: the app, bundle `tw.zyx.trip`: sign in, then the trip's map. Everyone signs in with Apple (`/api/app/apple`, a server nonce); the owner's Apple ID is linked to the owner on the server.
- `Trip/`: the screens and the client for trip.zyx.tw (UIKit, so iOS only). A card lets the person save a co-traveler's place too, put a saved place on a day for themselves, and move or take off a place they alone go to.
- `Share/`: the share extension `TripShare` (`tw.zyx.trip.share`): one tap sends a post to a trip's inbox.
- `Account/`: the trip.zyx.tw sign-in, kept in the keychain group `tw.zyx.trip` that the app and the share extension both read.

## Shared

- `Sources/ZyxKit/`: the logic without UI, tested with `swift test`. `Remote.swift`, `Stream.swift` and `Transcript.swift` are the wire types between kilod and its clients; `Markdown.swift` is used by both iPhone apps.
- `Design/`: the iPhone's `Space`, `Corner` and `Control` tokens, the floating glass card (`glassCard()`, `.card`), `glass(corner:)` and the round icon button (`RoundButton`, `roundButton(filled:)`).
- `iOS/`: `project.yml` (xcodegen) for the iPhone apps; `dev.sh` builds, signs and installs one on the iPhone (`SCHEME=Trip` for trip, `SCHEME=Zyx` for zyx); `upload.sh` sends one to TestFlight.

## Rules

- Read `DESIGN.md` before changing any screen, on the Mac or the iPhone, and check the change against it with a screenshot before calling it done. A correction about how something looks becomes a rule there in the same change.
- The phone's routes take a session id from a request and nothing else: never a pane, a path or a command. A file is named by the name kilod gave it, a key by a `RemoteKey` case.
- Read the system setting every time a switch's menu opens. Never cache a switch's state in the app.
- The sudoers rule allows exactly `/usr/bin/pmset -a disablesleep 0` and `1`. Never widen it. Check every sudoers file with `visudo -cf` before it lands in `/etc/sudoers.d`.
- `iOS/project.yml` lists each `Sources/ZyxKit` file the iPhone uses. CI builds every app unsigned for the simulator, so a file missing there fails CI, and keeps a screenshot of zyx with sample data (the `zyx-screenshot` artifact of the `ios` job). `iOS/dev.sh` is still the check on a real iPhone.
- These are the owner's own tools: a change merges on green CI and one real run, with no dual review.

## Verify

```sh
swift test                 # MacBook
scripts/kilod-check.sh     # kilo
```

kilod: after `scripts/kilo-install.sh`, `systemctl status kilo` is active and kilo.app lists the tabs.

kilo.app: open a tab, send a message with a pasted screenshot, then run `/model` and see the panel.

Stick: `status` answers through the daemon, and says `paused yes` after Ctrl+Option+F12:

```sh
curl -s -X POST -H "X-Fw-Token: $(cat ~/Library/Application\ Support/stick/token)" --data status http://127.0.0.1:9877/run
```

Dopamine: switch it in the kilo menu, then check `pmset -g | grep SleepDisabled`.

iPhone: open kilo with Tailscale on. The tabs list, a conversation opens, and a message sent there shows in kilo.app. From any other tailnet device every request answers 403.

zyx: open it with Tailscale on. The conversation with Kilo is there at once; a message sent there is answered, and the same conversation is a tab in kilo.app.

## Commits

Conventional Commits.
