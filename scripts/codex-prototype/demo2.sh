#!/bin/bash
# One Codex tab under a kilod of its own (own socket, state, transcripts), as scripts/kilod-check.sh makes one.
# The live kilod is never spoken to.
set -euo pipefail
here=$(dirname "$(realpath "$0")")
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
work=$(mktemp -d ~/.cache/kilo-scratch/codex-demo.XXXX); unit=kilo-codex-demo-$$.service
trap 'systemctl --user stop "$unit" 2>/dev/null || true; pkill -f "session .*$work" || true; echo "kept $work"' EXIT
mkdir -m 700 "$work/run" "$work/state" "$work/tasks"; mkdir "$work/home"
cp ~/src/zyx-tw/app-codex/scripts/kilo-policy.json "$work/state/policy.json"
ln -s "$here/kilo-codex.py" "$work/kilo-tui"; chmod +x "$here/kilo-codex.py"
export KILO_SOCKET=$work/run/kilo.sock
systemd-run --user --quiet --collect --unit "$unit" -p Delegate=yes -p KillMode=process \
  -E PATH="$PATH" -E KILO_SOCKET="$KILO_SOCKET" -E STATE_DIRECTORY="$work/state" -E ZYX_ACCOUNTS= -E KILO_CLAUDE_HOME="$work/home" \
  -E KILO_TASKS_STATE="$work/tasks" -E KILO_TASKS_LABEL=loki-test -E ZYX_TUI="$work/kilo-tui" ~/.local/bin/kilod
for _ in $(seq 50); do [ -S "$KILO_SOCKET" ] && break; sleep 0.1; done
python3 "$here/drive2.py" "$work" || true
echo "--- kilod's log"; journalctl --user -u "$unit" --no-pager -q -o cat | tail -40
