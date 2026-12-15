#!/usr/bin/env python3
"""Prototype (zyx-tw/app#297): one Codex tab, spoken to by kilod over kilo-tui's own link.

It takes kilo-tui's arguments, serves `<tui folder>/<pid>.link`, runs `codex app-server` over stdio, and writes the
conversation as Claude-shaped rows to `<projects>/<tab>.jsonl`, which kilod and the app already read. The tab's id never
changes; the Codex thread it maps to is kept beside the sockets in `<tab>.thread`.
"""
import base64, datetime, json, os, signal, socket, subprocess, sys, threading, uuid
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from tabprofile import flags, H

argv = sys.argv[1:]
def value(flag): return argv[argv.index(flag) + 1] if flag in argv and argv.index(flag) + 1 < len(argv) else None
TAB = value("--session").lower()
PROJECTS = value("--projects")
NOTE = value("--note") or ""
MCP = json.loads(value("--mcp") or '{"mcpServers": {}}')["mcpServers"]
PLACE = os.environ.get("KILO_TUI_DIR") or (os.environ.get("STATE_DIRECTORY") or H + "/.local/share/kilo") + "/tui"
os.makedirs(PLACE, mode=0o700, exist_ok=True); os.makedirs(PROJECTS, exist_ok=True)
LINK, THREAD = f"{PLACE}/{os.getpid()}.link", f"{PLACE}/{TAB}.thread"
ROWS = f"{PROJECTS}/{TAB}.jsonl"
SHIM = os.path.dirname(os.path.realpath(__file__)) + "/shim"
LIMITS = """House rules:
- Read the repo's AGENTS.md or CLAUDE.md before you change it. Repos are under ~/src; work in a git worktree of your own.
- Never print, copy or ask for a secret. Your sandbox cannot read the credential stores; do not look for a way around it.
- Never restart, stop or deploy a shared service (kilod, kilo-tasks, gateway) without home's word.
- Builds and tests run on the sandbox: `ssh sandbox`, with `heavy`. Wait for CI with `ci-wait <owner/repo> <pr>`.
- Everything on GitHub is in English. Speak to the person in Traditional Chinese."""

def log(words): print("kilo-codex: " + words, file=sys.stderr, flush=True)
def now(): return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")

# ---- the link to kilod ----
out = threading.RLock()
link, backlog, first_seen, go = None, [], threading.Event(), threading.Event()
state = {"turn": None, "thread": None, "ready": False, "said": "", "last": None, "model": "codex"}

def say(obj):
    global link
    line = (json.dumps(obj, ensure_ascii=False) + "\n").encode()
    with out:
        if link:
            try: link.sendall(line); return
            except OSError: link = None
        backlog.append(line); del backlog[:-20000]

def serve():
    if os.path.exists(LINK): os.unlink(LINK)
    s = socket.socket(socket.AF_UNIX); s.bind(LINK); os.chmod(LINK, 0o600); s.listen(8)
    while True:
        client, _ = s.accept()
        threading.Thread(target=listen, args=(client,), daemon=True).start()

def listen(client):
    global link
    with out:
        link = client
        if first_seen.is_set():
            kept = backlog[:]; backlog.clear()
            say({"type": "system", "subtype": "kilo_link", "session_id": TAB, "working": state["turn"] is not None, "ready": state["ready"]})
            for line in kept: client.sendall(line)
    for raw in client.makefile("rb"):
        if not first_seen.is_set(): first_seen.set(); go.wait()
        try: heard(json.loads(raw))
        except ValueError: pass
    with out:
        if link is client: link = None

# ---- the transcript ----
def row(kind, content, uid=None, **more):
    uid = uid or str(uuid.uuid4())
    message = {"role": kind, "content": content}
    if kind == "assistant": message.update(id="msg_" + uid[:8], type="message", model=state["model"])
    record = {"parentUuid": state["last"], "isSidechain": False, "type": kind, "message": message, "uuid": uid, "timestamp": now(),
              "sessionId": TAB, "cwd": H, "engine": "codex", **more}
    state["last"] = uid
    # One append per row: kilo-tasks appends the tab's name to the same file.
    with open(ROWS, "ab") as f: f.write((json.dumps(record, ensure_ascii=False) + "\n").encode())
    say({"type": kind, "message": message, "uuid": uid, "session_id": TAB, "parent_tool_use_id": None,
         **{k: v for k, v in more.items() if k in ("isApiErrorMessage", "error")}, **({"isReplay": True} if more.get("typed") else {})})

# ---- codex app-server ----
calls, number, nlock = {}, [0], threading.Lock()
def send(obj):
    with nlock: codex.stdin.write((json.dumps(obj) + "\n").encode()); codex.stdin.flush()
def rpc(method, params, timeout=60):
    with nlock: number[0] += 1; n = number[0]
    slot = calls[n] = {"done": threading.Event()}
    send({"id": n, "method": method, "params": params})
    if not slot["done"].wait(timeout): raise RuntimeError(f"{method}: no answer")
    if "error" in slot["msg"]: raise RuntimeError(f"{method}: {slot['msg']['error'].get('message')}")
    return slot["msg"]["result"]

def tool(item):
    """A Codex item as (tool name, input) the app draws; None for what is no tool."""
    kind = item["type"]
    if kind == "commandExecution": return "Bash", {"command": item["command"], "description": item["command"][:80]}
    if kind == "fileChange": return "Edit", {"file_path": ", ".join(c["path"] for c in item.get("changes", [])), "diff": "\n".join(c.get("diff", "") for c in item.get("changes", []))[:8000]}
    if kind == "mcpToolCall": return f"mcp__{item['server']}__{item['tool']}", item.get("arguments") or {}
    if kind == "webSearch": return "WebSearch", {"query": item.get("query", "")}
    return None

def result(item):
    if item["type"] == "commandExecution": return item.get("aggregatedOutput") or "", item.get("exitCode") not in (0, None) or item.get("status") in ("failed", "declined")
    if item["type"] == "mcpToolCall":
        if item.get("error"): return json.dumps(item["error"], ensure_ascii=False), True
        return "\n".join(b.get("text", "") for b in (item.get("result") or {}).get("content", [])), False
    return item.get("status") or "", item.get("status") in ("failed", "declined")

drawn = set()
def draw(item):
    if item["id"] in drawn or not tool(item): return
    drawn.add(item["id"]); name, given = tool(item)
    row("assistant", [{"type": "tool_use", "id": item["id"], "name": name, "input": given}])

def event(msg):
    method, p = msg["method"], msg.get("params") or {}
    if p.get("threadId") not in (None, state["thread"]): return  # a subagent's thread
    if method == "turn/started":
        with open(THREAD, "w") as f: f.write(state["thread"])
        state["turn"] = p["turn"]["id"]; state["said"] = ""
    elif method == "item/started" and p["item"]["type"] != "webSearch": draw(p["item"])
    elif method == "item/completed":
        item = p["item"]
        if item["type"] == "agentMessage" and item["text"].strip():
            state["said"] = item["text"]; row("assistant", [{"type": "text", "text": item["text"]}])
        elif tool(item):
            draw(item); text, bad = result(item)
            row("user", [{"type": "tool_result", "tool_use_id": item["id"], "content": text[:30000], "is_error": bool(bad)}])
        elif item["type"] == "contextCompaction": say({"type": "system", "subtype": "compact_boundary", "session_id": TAB})
    elif method == "turn/completed":
        turn = p["turn"]; state["turn"] = None; bad = turn["status"] == "failed"
        if turn["status"] == "interrupted": row("user", [{"type": "text", "text": "[Request interrupted by user]"}])
        if bad:
            error = turn.get("error") or {}
            # Never the words or the event kilod reads as a Claude account's limit: they would move the tab.
            full = error.get("codexErrorInfo") == "usageLimitExceeded"
            state["said"] = "Codex 額度用完，這張工單回到佇列。" if full else "Codex: " + (error.get("message") or "the turn failed")
            row("assistant", [{"type": "text", "text": state["said"]}], isApiErrorMessage=True, error="codex_quota" if full else "codex_error")
        say({"type": "result", "subtype": "error_during_execution" if bad else "success", "is_error": bad, "result": state["said"], "session_id": TAB})
    elif method == "thread/tokenUsage/updated": log("tokens " + json.dumps(p.get("tokenUsage", {}).get("total")))
    elif method in ("configWarning", "warning", "error"): log(f"{method}: {json.dumps(p)[:400]}")

def read():
    for raw in codex.stdout:
        try: msg = json.loads(raw)
        except ValueError: continue
        if "method" in msg and "id" in msg:
            # Approval policy `never`: what still asks is declined, never granted.
            log("declined " + msg["method"])
            answer = {"action": "decline", "content": None} if "elicitation" in msg["method"] else {"permissions": {}} if "permissions" in msg["method"] else {"decision": "decline"}
            send({"id": msg["id"], "result": answer})
        elif "method" in msg: event(msg)
        elif msg.get("id") in calls: slot = calls.pop(msg["id"]); slot["msg"] = msg; slot["done"].set()
    log("codex app-server ended"); finish(1)

# ---- from kilod ----
def heard(obj):
    if obj.get("type") == "control_request":
        n, request = obj["request_id"], obj["request"]; kind = request.get("subtype"); answer, error = {}, None
        if kind == "interrupt":
            if state["turn"]: rpc("turn/interrupt", {"threadId": state["thread"], "turnId": state["turn"]})
        elif kind == "get_settings": answer = {"applied": {"model": state["model"]}, "wanted": {}, "effective": {"enabledPlugins": {}}}
        elif kind != "initialize": error = f"A Codex tab does not answer {kind}."
        say({"type": "control_response", "response": {"subtype": "error", "request_id": n, "error": error} if error else {"subtype": "success", "request_id": n, "response": answer}})
    elif obj.get("type") == "user":
        content = obj["message"]["content"]; given = []
        blocks = [{"type": "text", "text": content}] if isinstance(content, str) else content
        for i, b in enumerate(blocks):
            if b["type"] == "text": given.append({"type": "text", "text": b["text"]})
            elif b["type"] == "image":
                path = f"{PLACE}/{TAB}-{uuid.uuid4().hex[:8]}.png"
                with open(path, "wb") as f: f.write(base64.b64decode(b["source"]["data"]))
                given.append({"type": "localImage", "path": path})
        uid = obj.get("uuid") or str(uuid.uuid4())
        row("user", content, uid, typed=True)
        try:
            if state["turn"]:
                try: rpc("turn/steer", {"threadId": state["thread"], "input": given, "expectedTurnId": state["turn"]}); return
                except RuntimeError as why: log(f"steer failed, a new turn: {why}")
            state["turn"] = rpc("turn/start", {"threadId": state["thread"], "input": given})["turn"]["id"]
        except RuntimeError as why:
            row("assistant", [{"type": "text", "text": f"Codex: {why}"}], isApiErrorMessage=True, error="codex_error")
            say({"type": "result", "subtype": "error_during_execution", "is_error": True, "result": str(why), "session_id": TAB})

def finish(code, *_):
    try: codex.terminate()
    except Exception: pass
    if os.path.exists(LINK): os.unlink(LINK)
    os._exit(code)

signal.signal(signal.SIGTERM, lambda *_: finish(0)); signal.signal(signal.SIGINT, lambda *_: finish(0))
threading.Thread(target=serve, daemon=True).start()
first_seen.wait()  # kilod has put this process in its cgroup: what starts now is in it too

def quoted(v): return json.dumps(v, ensure_ascii=False)
config = flags()
for name, server in MCP.items():
    if server.get("type") != "stdio": continue
    env = {"KILO_TAB_ID": TAB, **{k: v for k, v in os.environ.items() if k.startswith(("KILO_TASKS_", "KILO_SOCKET"))}}
    config += ["-c", f"mcp_servers.{name}={{command = {quoted(server['command'])}, args = {quoted(server['args'])}, default_tools_approval_mode = \"approve\", env = {{"
               + ", ".join(f"{k} = {quoted(v)}" for k, v in env.items()) + "}}"]
env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE") and k not in ("TMUX", "TMUX_PANE")}
env["PATH"] = f"{SHIM}:{H}/.local/bin:" + env.get("PATH", "")
codex = subprocess.Popen(["codex", "app-server", *config], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=sys.stderr, cwd=H, env=env)
threading.Thread(target=read, daemon=True).start()
rpc("initialize", {"clientInfo": {"name": "kilo", "title": "kilo", "version": "0"}}); send({"method": "initialized"})
start = {"cwd": H + "/src", "approvalPolicy": "never", "developerInstructions": NOTE + "\n\n" + LIMITS}
if os.path.exists(THREAD): got = rpc("thread/resume", {**start, "threadId": open(THREAD).read().strip(), "excludeTurns": True})
else: got = rpc("thread/start", start)
state.update(thread=got["thread"]["id"], model=got.get("model") or "codex", ready=True)
log(f"tab {TAB[:8]} is thread {state['thread']} on {state['model']}, permissions {json.dumps(got.get('activePermissionProfile') or got.get('sandbox'))[:200]}")
go.set()
threading.Event().wait()
