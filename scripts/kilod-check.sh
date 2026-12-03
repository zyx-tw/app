#!/bin/bash
# Checks kilod without touching the one kilo.service runs: a kilod of its own, on its own socket and state, with a
# stand-in Claude Code that starts a child as Claude Code starts its MCP servers. Run on kilo after a build:
# scripts/kilod-check.sh [path to kilod]. It opens tabs, follows one, sends it words, closes it, and checks that the
# watcher heard each change and that no process is left behind.
set -euo pipefail
kilod=${1:-.build/release/kilod}
work=$(mktemp -d)
# Whatever a failed check leaves: each stand-in's whole process group, then kilod.
cleanup() {
  for p in $(pgrep -f "$work/claude" || true); do kill -- -"$(ps -o pgid= -p "$p" | tr -d ' ')" 2>/dev/null || true; done
  kill "${pid:-0}" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work/run"
cat > "$work/claude" <<'FAKE'
#!/bin/bash
sleep 99999 &
while IFS= read -r line; do
  case "$line" in
    *'"initialize"'*) id=$(sed -E 's/.*"request_id":"([^"]+)".*/\1/' <<<"$line")
      echo "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":{}}}";;
    *'"type":"user"'*) echo '{"type":"assistant","message":{"content":[{"type":"text","text":"hi"}]}}'; sleep 1
      echo '{"type":"result","subtype":"success"}';;
  esac
done
FAKE
chmod +x "$work/claude"
export KILO_SOCKET=$work/run/kilo.sock STATE_DIRECTORY=$work/state ZYX_CLAUDE=$work/claude ZYX_ACCOUNTS=
if "$kilod" extra 2>/dev/null; then echo "FAIL: kilod took an argument"; exit 1; fi
"$kilod" 2>"$work/log" & pid=$!
for _ in $(seq 50); do [ -S "$KILO_SOCKET" ] && break; sleep 0.1; done
if "$kilod" 2>/dev/null; then echo "FAIL: a second kilod ran"; exit 1; fi
KILO_FAKE=$work/claude KILOD_PID=$pid python3 -I - <<'PY'
import json, os, socket, subprocess, sys, threading, time
path, fake, kilod = os.environ["KILO_SOCKET"], os.environ["KILO_FAKE"], int(os.environ["KILOD_PID"])
def connect(hello):
    s = socket.socket(socket.AF_UNIX); s.connect(path); s.sendall((json.dumps(hello) + "\n").encode()); return s
def once(hello):
    s = connect(hello); line = s.makefile().readline(); s.close(); return json.loads(line)
def left():
    # kilod's descendants, and any stand-in or child of one that lost its parent: nothing else is counted.
    parents = {}
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            try: parents[int(entry)] = int(open(f"/proc/{entry}/stat").read().rsplit(")", 1)[1].split()[1])
            except (OSError, IndexError, ValueError): pass
    def under(p):
        while p > 1:
            p = parents.get(p, 0)
            if p == kilod: return True
        return False
    def stray(p):
        try: return fake.encode() in open(f"/proc/{p}/cmdline", "rb").read() or open(f"/proc/{p}/cmdline", "rb").read() == b"sleep\x0099999\x00"
        except OSError: return False
    return sum(1 for p in parents if under(p) or (parents[p] == 1 and stray(p)))
heard = []
watch = connect({"watch": True})
threading.Thread(target=lambda: [heard.append(json.loads(l)) for l in watch.makefile()], daemon=True).start()
def tabs(): time.sleep(0.4); return heard[-1]["tabs"]
def check(what, ok):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok: sys.exit(1)
check("a watcher hears the tabs at once", tabs() == [])
a, b = once({"create": True})["id"], once({"create": True})["id"]
check("two new tabs, in order", [t["id"] for t in tabs()] == [a, b])
check("each runs with its child", left() == 4)
follow = connect({"attach": a}); lines = follow.makefile()
check("a client follows a tab", json.loads(lines.readline())["type"] == "zyx_attached")
follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "hi"}}) + "\n").encode())
check("the watcher hears it work", tabs()[0]["status"] == "Working")
time.sleep(1.5)
check("and go idle", tabs()[0]["status"] == "Idle")
check("closing answers", once({"close": a}) == {"ok": True})
check("the follower is let go", any(json.loads(l).get("reason") == "closed" for l in lines))
check("the watcher hears the tab go", [t["id"] for t in tabs()] == [b])
time.sleep(3.5)
check("nothing of the closed tab runs", left() == 2)
check("a closed tab is not followed", once({"attach": a})["reason"] == "missing")
once({"close": b}); time.sleep(3.5)
check("no process is left", left() == 0)
PY
echo "kilod-check passed"
