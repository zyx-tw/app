#!/usr/bin/env bash
# Checks the MCP panel's path through kilo-tui with Claude Code's own `claude mcp` commands: a server behind OAuth
# (scripts/fake-mcp-oauth.py) is told as needs-auth, signed in to through the page kilo-tui hands on and the
# browser's way back, then told as connected; mcp_reconnect starts Claude Code again. Claude Code's chat is the
# stand-in (scripts/fake-claude-tui.py); `claude mcp` is the real one, under a folder of settings of the check's
# own, so no account is touched. Run on kilo: scripts/kilo-tui-mcp-check.sh [path to kilo-tui]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tui=${1:-$here/../.build/release/kilo-tui}
work=$(mktemp -d -p "${XDG_CACHE_HOME:-$HOME/.cache}" kilo-tui-mcp.XXXXXX)
server=""
cleanup() {
  [ -n "$server" ] && kill "$server" 2>/dev/null || true
  [ -n "${KILO_CHECK_KEEP:-}" ] && { echo "kept $work"; return; }
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/config" "$work/home" "$work/tui" "$work/projects"
cp "$here/fake-claude-tui.py" "$work/claude"; chmod +x "$work/claude"
python3 -I "$here/fake-mcp-oauth.py" > "$work/port" & server=$!
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
CLAUDE_CONFIG_DIR="$work/config" claude mcp add --transport http -s user fakeoauth "http://127.0.0.1:$(head -n1 "$work/port")/mcp" > /dev/null
WORK=$work TUI=$(cd "$(dirname "$tui")" && pwd)/$(basename "$tui") python3 -I - <<'PY'
import json, os, socket, subprocess, sys, threading, time, urllib.request, uuid
work, tui = os.environ["WORK"], os.environ["TUI"]
env = dict(os.environ, ZYX_CLAUDE=work + "/claude", ZYX_DIR=work, KILO_TUI_DIR=work + "/tui", KILO_CLAUDE_HOME=work + "/home",
           KILO_FAKE_MCP_CONFIG=work + "/config")
run = subprocess.Popen([tui, "--session", str(uuid.uuid4()), "--projects", work + "/projects", "--config", work + "/home"],
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, env=env)
# kilo-tui talks over a socket of its own, which outlives a kilod: this is the kilod.
path = f"{work}/tui/{run.pid}.link"
for _ in range(100):
    if os.path.exists(path): break
    time.sleep(0.1)
sock = socket.socket(socket.AF_UNIX); sock.connect(path)
answers, lock = {}, threading.Condition()
def hear():
    for line in sock.makefile():
        event = json.loads(line)
        if event.get("type") == "control_response":
            with lock: answers[event["response"]["request_id"]] = event["response"]; lock.notify_all()
threading.Thread(target=hear, daemon=True).start()
def ask(subtype, seconds=150, **fields):
    rid = str(uuid.uuid4())
    sock.sendall((json.dumps({"type": "control_request", "request_id": rid, "request": {"subtype": subtype, **fields}}) + "\n").encode())
    with lock:
        lock.wait_for(lambda: rid in answers, seconds)
        return answers.get(rid, {"subtype": "error", "error": "no answer"})
def check(what, ok, said=None):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        print("said:", json.dumps(said)[:600]); run.terminate(); sys.exit(1)
def status(said):
    return {s["name"]: s["status"] for s in said.get("response", {}).get("mcpServers", [])}
said = ask("initialize")
check("kilo-tui answers initialize", said.get("subtype") == "success", said)
said = ask("mcp_status")
check("a server behind OAuth is told as needs-auth, from claude mcp list", status(said).get("fakeoauth") == "needs-auth", said)
check("where a server lives is not told", all(set(s) <= {"name", "status", "error"} for s in said["response"]["mcpServers"]), said)
said = ask("mcp_authenticate", serverName="fakeoauth")
page = said.get("response", {})
check("signing in hands on the page and the port the browser comes back to",
      said.get("subtype") == "success" and "/authorize?" in page.get("authUrl", "") and page.get("callbackExpected") is True
      and isinstance(page.get("callbackPort"), int), {"subtype": said.get("subtype"), "keys": sorted(page)})
class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a): return None
try:
    urllib.request.build_opener(Stay).open(page["authUrl"]); back = ""
except urllib.error.HTTPError as e:
    back = e.headers.get("Location", "")
check("the browser comes back to localhost on that port", back.startswith(f"http://localhost:{page['callbackPort']}/callback?"), {"back": back[:40]})
said = ask("mcp_oauth_callback_url", serverName="fakeoauth", callbackUrl=back)
check("the way back finishes Claude Code's own sign-in", said.get("subtype") == "success", said)
said = ask("mcp_status")
check("then the server is told as connected", status(said).get("fakeoauth") == "connected", said)
said = ask("mcp_oauth_callback_url", serverName="fakeoauth", callbackUrl=back)
check("a way back with no sign-in waiting is refused", said.get("subtype") == "error", said)
said = ask("mcp_toggle", serverName="fakeoauth", enabled=False)
check("turning a server off is refused, with why", said.get("subtype") == "error" and "/mcp" in said.get("error", ""), said)
starts = lambda: sum(1 for _ in open(work + "/starts")) if os.path.exists(work + "/starts") else 0
before = starts()
said = ask("mcp_reconnect", serverName="fakeoauth")
end = time.time() + 30
while time.time() < end and starts() == before: time.sleep(0.2)
check("reconnecting starts Claude Code again in the same conversation", said.get("subtype") == "success" and starts() == before + 1, said)
sock.shutdown(socket.SHUT_RDWR); sock.close(); run.terminate(); run.wait(10)
print("kilo-tui-mcp-check passed")
PY
