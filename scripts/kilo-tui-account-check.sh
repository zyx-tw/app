#!/usr/bin/env bash
# Checks that kilo-tui answers the dialog Claude Code shows on --resume of a conversation another account began:
# "Copy to <account> and continue", then "Continue". Claude Code's chat is the stand-in (scripts/fake-claude-tui.py,
# with KILO_FAKE_OTHER_ACCOUNT), which makes a branch with a session id of its own, as the real one does.
# Without the answer kilo-tui would give up after 90 seconds, and the check would fail at the first step.
# Run on kilo: scripts/kilo-tui-account-check.sh [path to kilo-tui]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tui=${1:-$here/../.build/release/kilo-tui}
work=$(mktemp -d -p "${XDG_CACHE_HOME:-$HOME/.cache}" kilo-tui-account.XXXXXX)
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
           KILO_FAKE_OTHER_ACCOUNT="1", KILO_FAKE_PROJECTS=work + "/projects", KILO_DETACH_LIMIT="2")
old = str(uuid.uuid4())
# The conversation so far holds a refusal at a limit, as the Kilo tab's did 150 times: a branch copies it.
folder = work + "/projects"
os.makedirs(folder, exist_ok=True)
with open(f"{folder}/{old}.jsonl", "w") as f:
    f.write(json.dumps({"type": "assistant", "uuid": str(uuid.uuid4()), "isApiErrorMessage": True, "error": "rate_limit", "message": {
        "role": "assistant", "model": "<synthetic>", "content": [{"type": "text", "text": "You've hit your weekly limit · resets Dec 10, 9am (UTC)"}]}}) + "\n")
run = subprocess.Popen([tui, "--session", old, "--resume", "--projects", work + "/projects", "--config", work + "/home"],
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
def check(what, ok, said=None):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        print("heard:", json.dumps(heard)[:600]); run.terminate(); sys.exit(1)
rid = str(uuid.uuid4())
sock.sendall((json.dumps({"type": "control_request", "request_id": rid, "request": {"subtype": "initialize"}}) + "\n").encode())
with lock:
    up = lock.wait_for(lambda: any(e.get("type") == "control_response" and e["response"].get("request_id") == rid for e in heard), 60)
check("kilo-tui gets past the account dialog and Claude Code is up", up)
with lock:
    lock.wait_for(lambda: any(e.get("subtype") == "init" and e.get("session_id") not in (None, old) for e in heard), 10)
moved = [e["session_id"] for e in heard if e.get("subtype") == "init" and e.get("session_id") not in (None, old)]
check("the tab follows the branch to its own session id", len(moved) == 1 and moved[0] != old)
time.sleep(3)
check("a refusal already in the conversation is not told again after the branch", not any(e.get("type") == "rate_limit_event" for e in heard))
sock.shutdown(socket.SHUT_RDWR); sock.close()
run.wait(timeout=30)
PY
echo "kilo-tui-account-check passed"
