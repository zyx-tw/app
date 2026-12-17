#!/bin/bash
# Checks that a tab stays the same tab when kilod moves it to another account (issue #293). Claude Code copies a
# conversation another account began: a new id, under a name of its own. The tab must keep its task, its name, its
# messages from home and, for home, its rights. Two made-up accounts, a stand-in Claude Code (scripts/fake-claude-tui.py
# with KILO_FAKE_ACCOUNT_COPIES), the real kilo-tui and the real kilo-tasks with a fake gh; nothing reaches GitHub or
# kilod's own tabs. Run on kilo after a build: scripts/kilod-move-check.sh [path to kilod].
set -euo pipefail
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
here=$(cd "$(dirname "$0")" && pwd)
kilod=$(realpath "${1:-.build/release/kilod}")
work=$(mktemp -d)
unit=kilo-move-check-$$.service
cleanup() {
  systemctl --user stop "$unit" 2>/dev/null || true
  [ -n "${KILO_CHECK_KEEP:-}" ] && { echo "kept $work"; return; }
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work/run" "$work/full" "$work/state" "$work/tasks"
mkdir -p "$work/home"
cp "$here/kilo-policy.json" "$work/state/policy.json"
cp "$here/fake-claude-tui.py" "$work/claude"
cat > "$work/claude-as" <<'AS'
#!/bin/bash
export ACCOUNT=$1 CLAUDE_CONFIG_DIR="$KILO_CLAUDE_HOME-$1"
shift
exec "$(dirname "$0")/claude" "$@"
AS
export KILO_SOCKET=$work/run/kilo.sock
# One open issue, o/r#9, until it is closed; every call is kept in gh.log.
cat > "$work/gh" <<'GH'
#!/usr/bin/python3 -I
import json, os, sys
here, a = os.path.dirname(os.path.abspath(__file__)), sys.argv[1:]
open(here + "/gh.log", "a").write(json.dumps(a) + "\n")
closed = os.path.exists(here + "/closed")
issue = {"number": 9, "title": "the moved task", "url": "https://github.com/o/r/issues/9", "labels": [{"name": "loki"}],
         "body": "", "createdAt": "2026-12-16T00:00:00Z", "state": "CLOSED" if closed else "OPEN"}
if a[:2] == ["search", "issues"]:
    print(json.dumps([dict(issue, repository={"nameWithOwner": "o/r"})] if "open" in a and not closed else []))
elif a[:2] == ["issue", "view"]: print(json.dumps(dict(issue, stateReason="COMPLETED", comments=[{"body": "<!-- kilo:done -->"}], closedByPullRequestsReferences=[])))
elif a[:2] == ["issue", "close"]: open(here + "/closed", "w").close()
GH
# kilo-tasks as kilod gives it to every tab, pointed at this check's own folders.
cat > "$work/kt" <<KT
#!/bin/bash
export KILO_SOCKET=$KILO_SOCKET GH_BIN=$work/gh KILO_TASKS_STATE=$work/tasks KILO_PROJECTS=$work/projects KILO_TASKS_OWNERS=o
export KILO_TASKS_GRACE=0 KILO_TASKS_UNIT=$work KILO_TASKS_NAMER=false
exec python3 -I $here/kilo-tasks "\$@"
KT
chmod +x "$work/claude" "$work/claude-as" "$work/gh" "$work/kt"
systemd-run --user --quiet --collect --unit "$unit" -p Delegate=yes \
  -E KILO_SOCKET="$KILO_SOCKET" -E STATE_DIRECTORY="$work/state" -E ZYX_CLAUDE_AS="$work/claude-as" \
  -E ZYX_ACCOUNTS="a b" -E ZYX_HOME_VOICE="$work/none.md" -E KILO_STOP_SETTLE=1 -E KILO_PERSON_NAME=python3 \
  -E KILO_LIMIT_MARGIN=1 -E KILO_LIMIT_RECHECK=2 -E KILO_MOVE_GAP=2 -E KILO_LIMIT_POLL=4 -E KILO_TUI_CONFIRM=10 \
  -E KILO_CLAUDE_HOME="$work/home" -E KILO_FAKE_ACCOUNT_COPIES=1 -E ZYX_KILO_MCP="$work/kt" \
  "$kilod"
for _ in $(seq 50); do [ -S "$KILO_SOCKET" ] && break; sleep 0.1; done
WORK=$work python3 -I - <<'PY'
import glob, json, os, socket, subprocess, sys, threading, time
work = os.environ["WORK"]; path = work + "/run/kilo.sock"
def connect(hello):
    s = socket.socket(socket.AF_UNIX); s.connect(path); s.sendall((json.dumps(hello) + "\n").encode()); return s
def once(hello):
    s = connect(hello); line = s.makefile().readline(); s.close(); return json.loads(line)
heard = []
watch = connect({"watch": True})
threading.Thread(target=lambda: [heard.append(json.loads(l)) for l in watch.makefile()], daemon=True).start()
def read(name): return open(f"{work}/{name}").read() if os.path.exists(f"{work}/{name}") else ""
def check(what, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        print("detail:", detail); print("tabs:", json.dumps(heard[-1], ensure_ascii=False)[:1500] if heard else "")
        for name in ("answers", "mcp", "internal"): print(name + ":", read(name)[-1200:])
        sys.exit(1)
def until(ok, seconds=40):
    end = time.time() + seconds
    while time.time() < end:
        if ok(): return True
        time.sleep(0.2)
    return ok()
def full(account, seconds):
    open(f"{work}/full/{account}", "w").write(f"{int(time.time()) + seconds} {int(time.time()) + seconds}")
def tabs(): return heard[-1]["tabs"] if heard else []
def after(old):
    """The tab that had the id `old` before the one it has now."""
    return next((t for t in tabs() if old in (t.get("was") or [])), {})
def say(id, words):
    s = connect({"attach": id}); s.makefile().readline()
    s.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": words}}) + "\n").encode())
    time.sleep(0.5); s.close()
def kt(*args):
    return subprocess.run([work + "/kt", *args], capture_output=True, text=True, timeout=60).stdout
def called(id, tool, given=None):
    """What the kilo MCP answers a tool call made from inside the tab."""
    count = len(read("mcp").splitlines())
    say(id, f"call mcp {tool} {json.dumps(given or {})}")
    check(f"the tab called {tool}", until(lambda: len(read("mcp").splitlines()) > count))
    result = json.loads(json.loads(read("mcp").splitlines()[-1])["said"])["result"]
    return result["isError"], result["content"][0]["text"]
def idle(id): return until(lambda: any(t["id"] == id and t["status"] == "Idle" for t in tabs()))
def transcript(id): return (glob.glob(f"{work}/**/{id}.jsonl", recursive=True) or [None])[0]
def state(): return json.load(open(work + "/tasks/state.json"))

full("a", 0); full("b", 0)
home = once({"home": True})[0]["id"]
# A conversation with nothing said in it is started afresh, not copied: home says something first.
say(home, "good morning")
check("home works", until(lambda: transcript(home) is not None) and idle(home))
t = once({"create": True})["id"]
say(t, "start on the task")
check("the tab works", until(lambda: transcript(t) and os.path.getsize(transcript(t)) > 0) and idle(t))
with open(transcript(t), "a") as f:
    f.write(json.dumps({"type": "custom-title", "customTitle": "#9 the moved task", "sessionId": t}) + "\n")
kt("claim", "o/r#9", t)

full("a", 600)
say(t, "hit limit 1")
check("at a's limit the tab goes on under b, as a copy with a new id",
      until(lambda: "answered-by-b" in read("answers") and after(t)))
now = after(t)["id"]
# Read at once: the name is in the copy before anybody hears of its id, however few processors the host has (#322).
check("the tab's name is in the copy by then", "#9 the moved task" in open(transcript(now)).read())
check("kilod lists the id it had before", after(t)["was"] == [t] and now != t)
error, said = called(now, "task_wait", {"why": "no"})
check("before any tick, the task is still the tab's: only the sentence is refused", error and "why:" in said, said)
def renamed(id):
    """Claude Code wrote its own name again after the tab's was carried into the copy."""
    rows = open(transcript(id)).read()
    return 0 <= rows.find("#9 the moved task") < rows.rfind("Branched session")
check("Claude Code names the copy again after a turn", until(lambda: renamed(now)))
check("and the tab keeps its own name", (time.sleep(1), idle(now) and after(t)["name"] == "#9 the moved task")[1], after(t))
open(work + "/tasks/on", "w").close()
for _ in range(3): kt("tick")
check("kilo-tasks binds the task to it: nothing lost, nothing told, no second tab, with dispatch on",
      state()["owners"]["o/r#9"]["tab"] == now and state()["fails"] == {} and len(tabs()) == 2
      and "排回佇列" not in read("internal"), state())

# Home moves too, and stays home: its rights are the same, and it reaches the tab by the id it knew.
# a is at its limit, so kilod's notice about the tab alone already moves it; else its own words do.
if not until(lambda: after(home), 10): say(home, "hit limit home")
check("home goes on under b, as a copy", until(lambda: after(home)))
moved = after(home)["id"]
check("it is the same home", until(lambda: once({"home": True})[0]["id"] == moved))
# satchel's send gate (zyx1121/satchel#52) reads home.json: the id home's running Claude Code resumed and its cgroup.
def claudes(resumed):
    """The stand-in Claude Codes of this check started with `--resume <resumed>`."""
    found = []
    for p in filter(str.isdigit, os.listdir("/proc")):
        try: args = open(f"/proc/{p}/cmdline", "rb").read().decode().split("\0")
        except OSError: continue
        if work + "/claude" in args[:3] and "--resume" in args and args[args.index("--resume") + 1:][:1] == [resumed]: found.append(p)
    return found
def within(pid, group):
    line = next((l for l in open(f"/proc/{pid}/cgroup").read().splitlines() if l.startswith("0::")), "0::")
    path = "/sys/fs/cgroup" + line[3:]
    return path == group or path.startswith(group + "/")
record = json.load(open(work + "/state/home.json"))
check("home.json names the moved home and the id its process was started with",
      record["id"] == moved and record.get("started") == home and home in record.get("past", []), record)
check("and that process's cgroup, which holds the Claude Code resuming that id",
      os.path.isdir(record.get("group", "")) and claudes(home) and all(within(p, record["group"]) for p in claudes(home)), record)
check("a work tab runs outside it", claudes(t) and not any(within(p, record["group"]) for p in claudes(t)), record)
idle(moved)
error, said = called(moved, "tab_send", {"tab": t, "words": "a word from home"})
check("home still sends to tabs, by the id it knew", not error and now in said, said)
check("and the tab gets it", until(lambda: "a word from home" in open(transcript(now)).read()))
idle(now)
error, said = called(now, "tab_close", {"tab": moved})
check("a work tab still has none of home's rights", error and "only home" in said, said)

# And back: a second move, of a tab that has moved before.
full("a", 0); full("b", 600)
time.sleep(3)
say(now, "hit limit 2")
check("a second move keeps the same tab", until(lambda: after(now)) and after(t)["was"] == [t, now], after(t))
last = after(t)["id"]
check("with its name", until(lambda: after(t)["name"] == "#9 the moved task"), after(t))
idle(last)
error, said = called(last, "task_done", {"ran": "the move check on this host", "saw": "the tab kept its task twice"})
check("task_done closes its task from the moved tab", not error and os.path.exists(work + "/closed"), said)
for one in (last, moved): once({"close": one})
PY
echo "kilod-move-check passed"
