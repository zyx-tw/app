#!/usr/bin/env bash
# Checks a Codex tab (`kilo-tui --engine codex`) against a stand-in for `codex app-server` (scripts/fake-codex.py):
# the link speaks as a Claude Code tab does, the transcript gets Claude-shaped rows, the sandbox and approval policy are
# fixed in the arguments, a sandbox that shows what it must hide stops the tab before any turn, out of quota is told
# once as kilod's own line and never in Claude Code's words, and a new kilo-tui resumes the same thread.
# Run on kilo or CI: scripts/kilo-tui-codex-check.sh [path to kilo-tui]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tui=${1:-$here/../.build/release/kilo-tui}
work=$(mktemp -d -p "${XDG_CACHE_HOME:-$HOME/.cache}" kilo-tui-codex.XXXXXX)
cleanup() {
  [ -n "${KILO_CHECK_KEEP:-}" ] && { echo "kept $work"; return; }
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/home/.codex" "$work/tui" "$work/projects"
# Hidden from the sandbox: the probe must not see it (the stand-in only pretends to look).
echo '{}' > "$work/home/.codex/auth.json"
WORK=$work TUI=$(cd "$(dirname "$tui")" && pwd)/$(basename "$tui") FAKE=$here/fake-codex.py python3 -I - <<'PY'
import json, os, socket, subprocess, sys, threading, time, uuid
work, tui, fake = os.environ["WORK"], os.environ["TUI"], os.environ["FAKE"]
log = work + "/codex.log"
base = dict(os.environ, HOME=work + "/home", ZYX_CODEX=fake, FAKE_CODEX_LOG=log, KILO_TUI_DIR=work + "/tui",
            KILO_DETACH_LIMIT="30", PATH="/usr/bin:/bin")
session = str(uuid.uuid4())
failed = []

def check(what, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + what + ("" if ok else f"\n     {str(detail)[:600]}"))
    if not ok: failed.append(what)

def start(*more, **env):
    run = subprocess.Popen([tui, "--engine", "codex", "--session", session, "--projects", work + "/projects",
                            "--note", "a work tab", *more], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           env=dict(base, **env))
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
    def send(obj): sock.sendall((json.dumps(obj) + "\n").encode())
    def wait(pred, t=20):
        with lock: return lock.wait_for(lambda: any(pred(e) for e in heard), t)
    return run, sock, heard, send, wait

def requests(method): return [json.loads(l) for l in open(log) if json.loads(l).get("method") == method]

# A sandbox that shows what it must hide: the tab ends before any thread or turn.
run, sock, heard, send, wait = start(FAKE_CODEX_LEAK="1")
send({"type": "control_request", "request_id": "h", "request": {"subtype": "initialize"}})
code = run.wait(timeout=30)
check("a sandbox that shows the credential stores stops the tab before any thread", code != 0 and not requests("thread/start"), code)
# A profile other than the one asked for: the same.
open(log, "w").close()
run, sock, heard, send, wait = start(FAKE_CODEX_PROFILE="other")
send({"type": "control_request", "request_id": "h", "request": {"subtype": "initialize"}})
check("another permission profile stops the tab before any turn", run.wait(timeout=30) != 0 and not requests("turn/start"))

open(log, "w").close()
run, sock, heard, send, wait = start()
send({"type": "control_request", "request_id": "h", "request": {"subtype": "initialize"}})
check("initialize is answered once Codex runs", wait(lambda e: e.get("type") == "control_response" and e["response"].get("request_id") == "h"))
argv = json.loads(open(log).readline())["argv"]
words = " ".join(argv)
check("Codex runs under the fixed profile and never asks", argv[0] == "app-server" and 'default_permissions="kilo-tab"' in argv
      and 'approval_policy="never"' in argv and "permissions.kilo-tab.filesystem=" in words, argv)
check("the home folder itself and the credential stores are not in the profile",
      f'"{work}/home" =' not in words and ".codex" not in words.split("filesystem=")[1].split("}")[0] and ":root" not in words, words)
started = requests("thread/start")[0]["params"]
check("the thread starts with approvals off and the house rules", started["approvalPolicy"] == "never"
      and "a work tab" in started["developerInstructions"] and "House rules" in started["developerInstructions"], started)
sent = str(uuid.uuid4())
send({"type": "user", "uuid": sent, "message": {"role": "user", "content": "hello"}})
check("the message is told taken under its id", wait(lambda e: e.get("type") == "user" and e.get("isReplay") and e.get("uuid") == sent))
check("the turn ends as Claude Code ends one", wait(lambda e: e.get("type") == "result" and e.get("result") == "echo: hello"))
check("its tool shows as a tool", any(e.get("type") == "assistant" and e["message"]["content"][0].get("name") == "Bash" for e in heard))
rows = [json.loads(l) for l in open(f"{work}/projects/{session}.jsonl")]
check("the transcript holds Claude-shaped rows, each marked codex", len(rows) >= 4 and all(r["engine"] == "codex" and r["sessionId"] == session for r in rows)
      and rows[0]["uuid"] == sent and rows[1]["parentUuid"] == rows[0]["uuid"], rows[:2])
check("the thread is kept once its first turn began", open(f"{work}/tui/{session}.thread").read() == "th-1")
send({"type": "user", "uuid": sent, "message": {"role": "user", "content": "hello"}})
time.sleep(1)
check("the same message sent again is not handed to Codex twice", len(requests("turn/start")) == 1)
send({"type": "control_request", "request_id": "s", "request": {"subtype": "get_settings"}})
check("get_settings tells the model Codex runs", wait(lambda e: e.get("type") == "control_response" and e["response"].get("request_id") == "s"
                                                    and e["response"]["response"]["applied"].get("model") == "gpt-fake"))
send({"type": "user", "message": {"role": "user", "content": "use up the quota"}})
check("out of quota is kilod's own line, with when it lifts", wait(lambda e: e.get("subtype") == "kilo_quota" and e.get("resets") == 1900000000))
check("and the turn ends failed", wait(lambda e: e.get("type") == "result" and e.get("is_error")))
said = " ".join(json.dumps(e, ensure_ascii=False) for e in heard if e.get("type") in ("assistant", "result")).lower()
check("never in Claude Code's words for a limit", "hit your" not in said and "rate_limit_event" not in json.dumps(heard), said[-300:])
check("the tab says it once", sum("額度用完" in json.dumps(e, ensure_ascii=False) for e in heard if e.get("type") == "assistant") == 1)
run.terminate(); run.wait(timeout=30)

# A new kilo-tui goes on with the same thread.
run, sock, heard, send, wait = start("--resume")
send({"type": "control_request", "request_id": "h2", "request": {"subtype": "initialize"}})
check("a new kilo-tui resumes the kept thread", wait(lambda e: e.get("type") == "control_response" and e["response"].get("request_id") == "h2")
      and requests("thread/resume") and requests("thread/resume")[-1]["params"]["threadId"] == "th-1")
run.terminate(); run.wait(timeout=30)
check("nothing of it is left running", subprocess.run(["pgrep", "-f", fake], capture_output=True).returncode != 0)
sys.exit(1 if failed else 0)
PY
echo "kilo-tui-codex-check passed"
