#!/bin/bash
# Installs kilod and kilo-tui on kilo as kilo.service, in place of the older zyx-remote.service.
# Run on kilo from the repository: KILO_BUILT=<folder> scripts/kilo-install.sh, the folder holding kilod and kilo-tui
# built elsewhere (the sandbox's swift:6.4 container, or CI's `kilod` artifact): a build on kilo takes the memory its
# sessions need. Without KILO_BUILT it builds here. Restarting stops every session; the tabs come back.
# The switch itself runs in a unit of its own: a shell of a session on kilo sits in the service it stops.
set -euo pipefail
cd "$(dirname "$0")/.."

# A trigger script edited in ~/.local/bin by hand is newer than the repo: it is never overwritten. The sum of
# what this script last installed is kept; a file that no longer matches it, nor the repo, stops the install
# before anything changes. Copy it into the repo, merge, then install again.
sums=~/.local/state/kilo-install/sums
mkdir -p "$(dirname "$sums")"
touch "$sums"
local_edits=""
for f in kilo-foreman kilo-nudge kilo-mail-watch kilo-stopfailure kilo-tasks kilo-golem kilo-inbox kilo-mcp-auth; do
  dest=~/.local/bin/$f
  [ -f "$dest" ] || continue
  cmp -s "scripts/$f" "$dest" && continue
  have=$(sha256sum "$dest" | cut -d' ' -f1)
  grep -qx "$f $have" "$sums" || local_edits="$local_edits $f"
done
if [ -n "$local_edits" ]; then
  echo "kilo-install: edited by hand in ~/.local/bin, newer than the repo:$local_edits" >&2
  echo "copy them into scripts/, merge, then run this again; nothing was installed" >&2
  exit 1
fi
built=${KILO_BUILT:-.build/release}
if [ -z "${KILO_BUILT:-}" ]; then
  scripts/stamp.sh
  swift build -c release --product kilod -j 3
  swift build -c release --product kilo-tui -j 3
fi
for f in kilod kilo-tui; do
  [ -x "$built/$f" ] || { echo "kilo-install: no $built/$f; nothing was installed" >&2; exit 1; }
done
# kilo-tui first: kilod runs every tab through the one beside it, and a new kilod with no kilo-tui starts none.
install -m 755 "$built/kilo-tui" ~/.local/bin/kilo-tui.new
mv ~/.local/bin/kilo-tui.new ~/.local/bin/kilo-tui
install -m 755 "$built/kilod" ~/.local/bin/kilod.new
mv ~/.local/bin/kilod.new ~/.local/bin/kilod
install -m 755 scripts/claude-as ~/.local/bin/claude-as
# The foreman: a user timer that tells the home conversation when a work tab stops or gets stuck.
install -m 755 scripts/kilo-foreman ~/.local/bin/kilo-foreman
install -d ~/.config/systemd/user
install -m 644 scripts/kilo-foreman.service scripts/kilo-foreman.timer ~/.config/systemd/user/
# The other triggers: a nudge twice a day, and new mail after each satchel sync (a drop-in for satchel-sync).
install -m 755 scripts/kilo-nudge scripts/kilo-mail-watch ~/.local/bin/
# The StopFailure hook that ~/.claude/settings.json names: a turn that ended on an API error tells home at once.
install -m 755 scripts/kilo-stopfailure ~/.local/bin/kilo-stopfailure
install -m 644 scripts/kilo-nudge.service scripts/kilo-nudge.timer scripts/kilo-mail-watch.service ~/.config/systemd/user/
# The task dispatcher: open issues labelled loki drive the work tabs. Its switch stays as it was (off when new).
install -m 755 scripts/kilo-tasks ~/.local/bin/kilo-tasks
install -m 644 scripts/kilo-tasks.service ~/.config/systemd/user/
install -m 755 scripts/kilo-golem ~/.local/bin/kilo-golem
install -m 644 scripts/kilo-golem.service ~/.config/systemd/user/
# Dependabot alerts (zyx1121/backlog#109): a daily run keeps every repository's alerts on and its hook to golem.
install -m 755 scripts/kilo-dependabot ~/.local/bin/kilo-dependabot
install -m 644 scripts/kilo-dependabot.service scripts/kilo-dependabot.timer ~/.config/systemd/user/
# The MacBook's side of the sweep (issue #377): one folder per task for build files, removed with the task. A MacBook
# asleep only skips this copy; the next install brings it.
scp -q -o BatchMode=yes -o ConnectTimeout=10 scripts/kilo-workbench workbench:.local/bin/kilo-workbench \
  || echo "kilo-install: the MacBook did not take kilo-workbench; install it again when it is awake" >&2
# The portal inbox: its event stream tells home of new posts (issue #276).
install -m 755 scripts/kilo-inbox ~/.local/bin/kilo-inbox
install -m 644 scripts/kilo-inbox.service ~/.config/systemd/user/
# MCP sign-ins (zyx1121/backlog#38): every account's copy moves together, and a timer renews them.
install -m 755 scripts/kilo-mcp-auth ~/.local/bin/kilo-mcp-auth
install -m 644 scripts/kilo-mcp-auth.service scripts/kilo-mcp-auth.timer scripts/kilo-mcp-auth-sync.service \
  scripts/kilo-mcp-auth-sync.path ~/.config/systemd/user/
# Shared MCP servers (issue #359): one copy of each plugin's stdio server for every tab. The accounts allowed the
# person's own servers are in ~/.config/kilo-mcp/share.json, kept on kilo only (kilo-mcp-share says how).
install -m 755 scripts/kilo-mcp-plugin scripts/kilo-mcp-share scripts/kilo-mcp-proxy ~/.local/bin/
install -d ~/.config/kilo-mcp
sed "s#\$HOME/#$HOME/#g" scripts/kilo-mcp-shared.json > ~/.config/kilo-mcp/shared.json
install -m 644 scripts/kilo-mcp-shared.service ~/.config/systemd/user/
install -d ~/.config/systemd/user/satchel-sync.service.d
install -m 644 scripts/kilo-mail-watch.conf ~/.config/systemd/user/satchel-sync.service.d/mail-watch.conf
(cd scripts && sha256sum kilo-foreman kilo-nudge kilo-mail-watch kilo-stopfailure kilo-tasks kilo-golem kilo-inbox kilo-mcp-auth | awk '{print $2, $1}') > "$sums"
XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} systemctl --user daemon-reload
XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} systemctl --user enable --now kilo-foreman.timer kilo-nudge.timer kilo-dependabot.timer kilo-mcp-auth.timer kilo-mcp-auth-sync.path kilo-mcp-shared.service kilo-tasks.service kilo-golem.service kilo-inbox.service
# A new kilo-tasks runs at once; it restarts alone, never kilod.
XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} systemctl --user restart kilo-tasks.service kilo-golem.service kilo-inbox.service
install -m 755 scripts/kilo-ask-secret ~/.local/bin/kilo-ask-secret
# Secrets asked for with --ttl go once their deadline passes (zyx1121/backlog#90).
install -m 644 scripts/kilo-ask-secret-expire.service scripts/kilo-ask-secret-expire.timer ~/.config/systemd/user/
XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} systemctl --user daemon-reload
XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} systemctl --user enable --now kilo-ask-secret-expire.timer
# How a work tab reports to home (the note kilod gives every work tab names it).
install -m 755 scripts/kilo-report ~/.local/bin/kilo-report
# How Kilo reads what the zyx app synced from Apple Health.
install -m 755 scripts/kilo-health ~/.local/bin/kilo-health
# How Kilo reads the places the zyx app saw the person stay at.
install -m 755 scripts/kilo-places ~/.local/bin/kilo-places
install -m 755 scripts/kilo-day ~/.local/bin/kilo-day
# The Life page's 7 days, which kilod runs for `GET /life` and home reads in words.
install -m 755 scripts/kilo-life ~/.local/bin/kilo-life
# How Kilo reads and writes the person's reminders and calendar on the iPhone.
install -m 755 scripts/kilo-agenda ~/.local/bin/kilo-agenda
# How Kilo searches, adds and fills the person's contacts on the iPhone.
install -m 755 scripts/kilo-contacts ~/.local/bin/kilo-contacts
# How Kilo finds, looks at and puts the person's photos in albums on the iPhone.
install -m 755 scripts/kilo-photos ~/.local/bin/kilo-photos
# How Kilo reads the person's music library and plays and pauses the Music app on the iPhone.
install -m 755 scripts/kilo-music ~/.local/bin/kilo-music
# How Kilo looks at the Bluetooth devices around the person's iPhone.
install -m 755 scripts/kilo-bluetooth ~/.local/bin/kilo-bluetooth
# How Kilo lists and switches the accessories and scenes of the person's home (HomeKit) on the iPhone.
install -m 755 scripts/kilo-home ~/.local/bin/kilo-home
# What waits for the phone (issue #371).
install -m 755 scripts/kilo-phone ~/.local/bin/kilo-phone
# How Kilo reads how the person moved (the iPhone's motion activity), and what kilo-day reads it with.
install -m 755 scripts/kilo-motion ~/.local/bin/kilo-motion
install -m 755 scripts/kilo-screentime ~/.local/bin/kilo-screentime
# The health nudges (`kilo-health nudge <kind>`), one timer each. Installed, never enabled here: each is turned on,
# or off, by hand (`systemctl --user enable --now kilo-health-<kind>.timer`), and an install keeps that choice.
install -m 644 scripts/kilo-health-nudge@.service scripts/kilo-health-watch.timer scripts/kilo-health-week.timer \
  scripts/kilo-health-alert.timer scripts/kilo-health-bedtime.timer ~/.config/systemd/user/
# The Monday lab dinner into Apple Health (`kilo-health bento`): installed the same way, on or off by hand.
install -m 644 scripts/kilo-health-bento.service scripts/kilo-health-bento.timer ~/.config/systemd/user/
XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)} systemctl --user daemon-reload
sudo install -m 644 scripts/kilo.service /etc/systemd/system/kilo.service
sudo install -d -m 700 -o "$USER" -g "$USER" /var/lib/kilo
# The models every new conversation starts on: written once, never over a policy already there.
[ -e /var/lib/kilo/policy.json ] || install -m 600 scripts/kilo-policy.json /var/lib/kilo/policy.json

old=~/.local/share/zyx
if [ -f /etc/systemd/system/zyx-remote.service ]; then
  # The tabs to start from: the conversations zyx-remote runs now, read from its own cgroup only.
  if [ ! -s /var/lib/kilo/tabs.json ]; then
    group=/sys/fs/cgroup$(systemctl show -p ControlGroup --value zyx-remote.service)
    now=$(date +%s%3N)
    tmp=$(mktemp /var/lib/kilo/tabs.XXXXXX)
    { cat "$group/cgroup.procs" 2>/dev/null || true; } | while read -r pid; do
      tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true; echo
    done | grep -oE -- '--(resume|session-id) [0-9a-f-]{36}' | awk '{print $2}' | sort -u \
      | jq -R --argjson now "$now" '{id: ., opened: $now}' | jq -s . > "$tmp"
    jq -e 'type == "array"' "$tmp" >/dev/null
    mv "$tmp" /var/lib/kilo/tabs.json
  fi
  [ -f "$old/picked.json" ] && [ ! -f /var/lib/kilo/picked.json ] && cp "$old/picked.json" /var/lib/kilo/picked.json
  sudo systemctl disable zyx-remote.service
fi
sudo systemctl daemon-reload
sudo systemctl enable kilo.service
# Stop the old, start the new, and clear what the old left: outside this shell's cgroup.
sudo systemd-run --quiet --collect --unit "kilo-switch-$(date +%s)" /bin/bash -c "
  systemctl stop zyx-remote.service 2>/dev/null || true
  rm -f /etc/systemd/system/zyx-remote.service
  systemctl daemon-reload
  rm -f /home/$USER/.local/bin/zyx-remote $old/attach.sock $old/closed.json $old/picked.json
  pkill -u $USER -x zyx-remote || true
  systemctl restart kilo.service"
echo "kilo.service restarts in its own unit: systemctl status kilo.service"
