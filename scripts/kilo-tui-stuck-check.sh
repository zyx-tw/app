#!/usr/bin/env bash
# Checks that a screen kilo-tui does not know no longer ends the tab: it hands the screen on (`kilo_stuck`), takes the
# key the person presses (`press`), and says the screen is gone (`kilo_stuck_clear`) once Claude Code is up.
# The stand-in (scripts/fake-claude-tui.py, with KILO_FAKE_UNKNOWN_DIALOG) shows a screen only Enter gets past.
# Run on kilo: scripts/kilo-tui-stuck-check.sh [path to kilo-tui]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tui=${1:-$here/../.build/release/kilo-tui}
work=$(mktemp -d -p "${XDG_CACHE_HOME:-$HOME/.cache}" kilo-tui-stuck.XXXXXX)
cleanup() {
  [ -n "${KILO_CHECK_KEEP:-}" ] && { echo "kept $work"; return; }
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/home" "$work/tui" "$work/projects"
cp "$here/fake-claude-tui.py" "$work/claude"; chmod +x "$work/claude"
WORK=$work TUI=$(cd "$(dirname "$tui")" && pwd)/$(basename "$tui") python3 -I - <<'PY'
import json, os, socket, subprocess, sys, threading, time, uuid
work, tui = os.environ["WORK"], os.environ["TUI"]
env = dict(os.environ, ZYX_CLAUDE=work + "/claude", ZYX_DIR=work, KILO_TUI_DIR=work + "/tui", KILO_CLAUDE_HOME=work + "/home",
           KILO_FAKE_UNKNOWN_DIALOG="1", KILO_STUCK_AFTER="4", KILO_DETACH_LIMIT="2")
session = str(uuid.uuid4())
run = subprocess.Popen([tui, "--session", session, "--projects", work + "/projects", "--config", work + "/home"],
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, env=env)
# kilo-tui talks over a socket of its own, which outlives a kilod: this is the kilod.
path = f"{work}/tui/{run.pid}.link"
for _ in range(100):
    if os.path.exists(path): break
    time.sleep(0.1)
sock = socket.socket(socket.AF_UNIX); sock.connect(path)
heard, lock = [], threading.Condition()
def hear():
    for line in sock.makefile():
        with lock: heard.append(json.loads(line)); lock.notify_all()
threading.Thread(target=hear, daemon=True).start()
def check(what, ok):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        print("heard:", json.dumps(heard)[:800]); run.terminate(); sys.exit(1)
def send(request):
    rid = str(uuid.uuid4())
    sock.sendall((json.dumps({"type": "control_request", "request_id": rid, "request": request}) + "\n").encode())
    return rid
hello = send({"subtype": "initialize"})
with lock:
    stuck = lock.wait_for(lambda: any(e.get("subtype") == "kilo_stuck" for e in heard), 30)
check("the screen is handed on, and the tab is still there", stuck and run.poll() is None)
shown = next(e for e in heard if e.get("subtype") == "kilo_stuck")["text"]
check("it carries the words of the screen", "first-time setup wizard" in shown)
pressed = send({"subtype": "press", "key": "enter"})
with lock:
    ok = lock.wait_for(lambda: any(e.get("type") == "control_response" and e["response"].get("request_id") == pressed
                                   and e["response"].get("subtype") == "success" for e in heard), 10)
check("the key the person pressed is taken", ok)
with lock:
    up = lock.wait_for(lambda: any(e.get("type") == "control_response" and e["response"].get("request_id") == hello for e in heard), 30)
check("Claude Code is up after the key", up)
with lock:
    clear = lock.wait_for(lambda: any(e.get("subtype") == "kilo_stuck_clear" for e in heard), 10)
check("kilo-tui says the screen is gone", clear)
sock.shutdown(socket.SHUT_RDWR); sock.close()
run.wait(timeout=30)
PY
echo "kilo-tui-stuck-check passed"
