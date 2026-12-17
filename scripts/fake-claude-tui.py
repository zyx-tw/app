#!/usr/bin/python3 -I
"""A stand-in for Claude Code, for kilod's checks: its interactive mode in a terminal, and `-p` only for the usage
an account reads. It draws a prompt between two rules and a footer, takes bracketed paste and Return, writes a
transcript as Claude Code does, asks its questions through the hooks `--settings` names, and starts two children
(one in its process group, one that leaves it), as Claude Code starts its MCP servers and the Bash tool its shells.

What it did goes to files beside it: `starts` (each start's arguments and whether a Claude Code's marks reached it),
`answers` (each hook's answer), `internal`, `resumed`, `queued`, `credits`. Words it acts on:
"need permission", "ask me", "work long", "rename to <name>" (a name in the middle of a turn), "compact now" (a compact summary in the transcript), "wait on a shell" (a shell in the background that never ends), "wait briefly", "wait and stall", "wait and go quiet" (a shell whose notice comes 2 seconds after the turn: answered late, answered still waiting, never answered), "work in the background" (a shell whose notice comes 3 seconds after
the turn), "leave a shell running" (a shell named as Claude Code's Bash names its own, still running after the turn), "keep me queued" (never taken), "need credits", "meet the credits menu", "meet an odd menu", "/panel", "hit limit",
"quiet limit", "call mcp <tool> <arguments>" (a call to the `kilo` MCP server `--mcp-config` names, its answer in
`mcp`), and kilod's own `kilo-internal` and restart note. Any other words are answered "hi", then, a second
later, "All done: the report is here."
"""
import json, shutil, os, select, signal, subprocess, sys, threading, time, tty, uuid

here = os.path.dirname(os.path.abspath(__file__))
account = os.environ.get("ACCOUNT", "none")
args = sys.argv[1:]
if args[:1] == ["mcp"] and os.environ.get("KILO_FAKE_MCP_CONFIG"):
    # Claude Code's own `claude mcp` commands, run for real against a folder of settings kept for the check
    # ("default": the user's own, read only).
    if os.environ["KILO_FAKE_MCP_CONFIG"] != "default":
        os.environ["CLAUDE_CONFIG_DIR"] = os.environ["KILO_FAKE_MCP_CONFIG"]
    os.execvp(os.environ.get("KILO_REAL_CLAUDE", "claude"), ["claude"] + args)


def flag(name):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else None


def record(name, line):
    with open(os.path.join(here, name), "a") as f:
        f.write(line + "\n")


def limits():
    """`full/<account>`: when a refusal says the limit lifts, and when the account's usage says it does."""
    try:
        refuse, real = open(os.path.join(here, "full", account)).read().split()[:2]
        return int(refuse), int(real)
    except Exception:
        return 0, 0


# -p: only an account's usage and the models, as `Account` reads them; nothing goes to a model.
if "-p" in args:
    for line in sys.stdin:
        try:
            ask = json.loads(line)
        except ValueError:
            continue
        if ask.get("type") != "control_request":
            continue
        sub, rid = ask["request"].get("subtype"), ask["request_id"]
        if sub == "get_usage":
            _, real = limits()
            full = real > time.time()
            at = time.strftime("%Y-%m-%dT%H:%M:%S.476355+00:00", time.gmtime(real)) if full else None
            model = open(os.path.join(here, "full", account + ".model")).read().strip() if os.path.exists(os.path.join(here, "full", account + ".model")) else None
            scoped = [{"kind": "weekly_scoped", "percent": 100, "resets_at": time.strftime("%Y-%m-%dT%H:%M:%S+00:00", time.gmtime(time.time() + 7200)),
                       "scope": {"model": {"display_name": model}}}] if model else []
            body = {"rate_limits": {"five_hour": {"utilization": 100 if full else 0, "resets_at": at},
                                    "seven_day": {"utilization": 10, "resets_at": None},
                                    "limits": [{"kind": "session", "percent": 100 if full else 0, "resets_at": at, "scope": None}] + scoped}}
        elif sub == "list_models":
            body = []
        else:
            body = {}
        print(json.dumps({"type": "control_response", "response": {"subtype": "success", "request_id": rid, "response": body}}), flush=True)
    sys.exit(0)

record("starts", json.dumps({"argv": args, "account": account, "cwd": os.getcwd(), "home": os.environ.get("KILO_CLAUDE_HOME"), "entrypoint": os.environ.get("CLAUDE_CODE_ENTRYPOINT"),
                             "claudecode": os.environ.get("CLAUDECODE")}))
session = (flag("--session-id") or flag("--resume")).lower()
model = flag("--model")
settings = json.loads(flag("--settings") or "{}")
config = os.environ.get("CLAUDE_CONFIG_DIR") or os.environ.get("KILO_CLAUDE_HOME") or os.path.expanduser("~/.claude")
store = os.environ.get("KILO_CLAUDE_HOME") or config
projects = os.environ.get("KILO_FAKE_PROJECTS") or os.path.join(store, "projects", os.getcwd().replace("/", "-").replace(".", "-"))
os.makedirs(projects, exist_ok=True)
os.makedirs(os.path.join(config, "sessions"), exist_ok=True)
# Named after this fixture's folder, so a check counts its own children and no other run's.
child = os.path.join(here, "child")
children = [subprocess.Popen(["bash", "-c", f'exec -a "{child}" sleep 99999']),
            subprocess.Popen(["setsid", "bash", "-c", f'exec -a "{child}" sleep 99998'])]

lock = threading.RLock()
state = {"input": "", "working": False, "queue": [], "images": 0, "pictures": [], "dialog": 0, "cursor": 0}
# `KILO_FAKE_OTHER_ACCOUNT`: a resume asks first, as Claude Code does for a conversation another account began.
# Level 1 is "Exit, Change login, Copy to this account and continue"; level 2 "Continue, Go Back", which starts on Go Back.
if os.environ.get("KILO_FAKE_OTHER_ACCOUNT") and flag("--resume"):
    state["dialog"] = 1


def owner(of, name=None):
    """`KILO_FAKE_ACCOUNT_COPIES`: the account a conversation began under, kept beside the transcripts; `name` keeps it."""
    path = os.path.join(projects, of + ".owner")
    if name:
        open(path, "w").write(name)
    return open(path).read() if os.path.exists(path) else None


# With it, only a conversation that another account began asks first, as the real one does.
copies = bool(os.environ.get("KILO_FAKE_ACCOUNT_COPIES"))
if copies:
    if owner(session) not in (None, account) and flag("--resume"):
        state["dialog"] = 1
    elif not owner(session):
        owner(session, account)
# The name Claude Code gives a copy, which it writes into the transcript again after every turn.
copy_name = None
# `KILO_FAKE_UNKNOWN_DIALOG`: a screen kilo-tui does not know, which only Enter gets past (level 3).
if os.environ.get("KILO_FAKE_UNKNOWN_DIALOG"):
    state["dialog"] = 3


# The menu Claude Code 2.1.348 opens in the middle of a conversation when its model now needs usage credits, recorded
# from the real one on 2026-12-16 (its rule left out). It holds the turn back (level 4), and Esc ends that turn with
# `apiError` `consent_unanswered`. Level 5 is a panel that holds no turn, as `/model` opens; level 6 a menu nobody
# knows that holds the turn and writes nothing once it is closed.
CREDITS_MENU = """  Fable now runs on usage credits

  Fable runs on usage credits, purchased separately from your plan.

  You don't have usage credits yet.

  ❯ Switch to Opus 5.5 and continue
    Usage credit requests are turned off for your organization.

  enter to confirm · esc to cancel"""
menu_closed = threading.Event()


def menu(level):
    with lock:
        state["dialog"] = level
        menu_closed.clear()
    write_session()
    draw()
    if level == 5: return
    menu_closed.wait()


def close_menu():
    with lock: state["dialog"] = 0
    write_session()
    draw()
    menu_closed.set()


def write_session():
    with open(os.path.join(config, "sessions", f"{os.getpid()}.json"), "w") as f:
        json.dump({"pid": os.getpid(), "sessionId": session, "cwd": os.getcwd(), "startedAt": int(time.time() * 1000),
                   **({"status": "waiting", "waitingFor": "dialog open"} if state["dialog"] >= 4 else {"status": "idle"})}, f)


def row(obj):
    obj.setdefault("sessionId", session)
    obj.setdefault("entrypoint", "cli")
    with open(os.path.join(projects, session + ".jsonl"), "a") as f:
        f.write(json.dumps(obj, separators=(",", ":")) + "\n")


def assistant(text, error=False, code=None):
    message = {"role": "assistant", "model": "<synthetic>" if error else (model or "claude-opus-5-5"), "content": [{"type": "text", "text": text}]}
    extra = {"isApiErrorMessage": True, **({"apiError": code} if code else {"error": "rate_limit"})} if error else {}
    row({"type": "assistant", "uuid": str(uuid.uuid4()), "message": message, **extra})


def draw():
    with lock:
        shown = state["input"].replace("\n", " ")
        foot = "  ⏵⏵ bypass permissions on (shift+tab to cycle)" + (" · esc to interrupt" if state["working"] else "")
        rule = "─" * 80
        screen = ["Claude Code (stand-in)", "", rule, "❯ " + shown, rule, foot]
        if state["dialog"]:
            def option(i, words): return ("  ❯ " if state["cursor"] == i else "    ") + words
            if state["dialog"] == 4:
                screen = [rule] + CREDITS_MENU.split("\n")
            elif state["dialog"] >= 5:
                # No hint kilo-tui could know by its words.
                screen = ["A panel of the stand-in", "  > one", "    two"]
            elif state["dialog"] == 3:
                screen = ["Welcome to the stand-in.", "", "  Run the first-time setup wizard? (nothing to set up)", "  Press Enter to go on"]
            elif state["dialog"] == 1:
                screen = ["Earlier turns of the conversation scroll above.", "", rule, "  This session belongs to another account",
                          "  Started as    another account", "  Logged in as  claude@fake", option(0, "Exit Claude Code"),
                          option(1, "Change login"), option(2, "Copy to claude@fake and continue"), "  Enter to confirm · Esc to exit"]
            else:
                screen = ["Earlier turns of the conversation scroll above.", "", rule, "  Copy this session to claude@fake?",
                          "  Continuing this conversation in a new account shares its history.", option(0, "Continue"),
                          option(1, "Go Back"), "  Enter to confirm · Esc to cancel"]
    os.write(1, ("\x1b[2J\x1b[H" + "\r\n".join(screen)).encode())


def hook(event, tool, tool_input, label, cwd=None):
    """Asks through the hook `--settings` names, as Claude Code does, and keeps the answer."""
    hooks = settings.get("hooks", {}).get(event, [])
    command = hooks[0]["hooks"][0]["command"] if hooks else None
    call = {"hook_event_name": event, "tool_name": tool, "tool_input": tool_input, "tool_use_id": "t-" + label, "session_id": session}
    if cwd:
        call["cwd"] = cwd
    if not command:
        return None
    done = subprocess.run(command, shell=True, input=json.dumps(call), capture_output=True, text=True)
    out = json.loads(done.stdout or "{}").get("hookSpecificOutput", {})
    if event == "PermissionRequest":
        decision = out.get("decision", {})
        response = {"behavior": decision.get("behavior"), "updatedInput": decision.get("updatedInput")}
    else:
        response = {"behavior": out.get("permissionDecision"), "updatedInput": out.get("updatedInput")}
    record("answers", json.dumps({"type": "control_response", "response": {"subtype": "success", "request_id": label, "response": response}}))
    return response


def turn(text, pictures):
    global session
    if text.startswith("/clear"):
        row({"type": "user", "uuid": str(uuid.uuid4()), "message": {"role": "user", "content": "<command-name>/clear</command-name>\n<command-message>clear</command-message>"}})
        session = str(uuid.uuid4())
        write_session()
        return
    if "keep me queued" in text:
        record("queued", json.dumps({"words": text}))
        return
    content = [{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": ""}} for _ in pictures]
    content = content + [{"type": "text", "text": text}] if pictures else text
    row({"type": "user", "uuid": str(uuid.uuid4()), "message": {"role": "user", "content": content}})
    refuse, real = limits()
    held = os.path.join(here, "full", account + ".model")
    share = open(held).read().strip() if os.path.exists(held) else None
    if share and model and share.lower() in model.lower() and not text.startswith("/"):
        # The model's own weekly share is used up: every turn on it is refused; the account runs every other model.
        record("answers", f"refused-{account}-{share.lower()}")
        assistant(f"You've hit your {share} limit · resets 9pm (UTC)", error=True)
    elif "kilod 剛重啟" in text:
        record("resumed", json.dumps({"message": {"content": text}}, ensure_ascii=False))
        assistant("going on")
    elif "kilo-internal" in text:
        record("internal", json.dumps({"message": {"content": text}}, ensure_ascii=False))
        assistant("noted")
    elif "need an ask rule" in text:
        # What Claude Code 2.1.351 sends in bypassed mode for a call an `ask` rule names (issue #334): the hook is
        # not told why. The rule is in `proj/.claude/settings.json` beside this file.
        hook("PermissionRequest", "Bash", {"command": "touch /tmp/ask-probe-check"}, "p3", cwd=os.path.join(here, "proj"))
    elif "need a connector" in text:
        hook("PermissionRequest", "mcp__portal__send", {"text": "hi"}, "p4")
    elif "need permission" in text:
        hook("PermissionRequest", "Bash", {"command": "rm -f *"}, "p1")
        hook("PreToolUse", "AskUserQuestion", {"questions": []}, "p2")
    elif "ask me" in text:
        question = {"questions": [{"question": "Which one?", "header": "Pick", "options": [{"label": "A"}, {"label": "B"}], "multiSelect": False}]}
        answer = hook("PreToolUse", "AskUserQuestion", question, "q1") or {}
        row({"type": "assistant", "uuid": str(uuid.uuid4()), "message": {"role": "assistant", "model": model or "m", "content": [
            {"type": "tool_use", "id": "t-q1", "name": "AskUserQuestion", "input": question}]}})
        row({"type": "user", "uuid": str(uuid.uuid4()), "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "t-q1", "content": json.dumps((answer.get("updatedInput") or {}).get("answers"))}]}})
        assistant("thanks")
    elif "compact now" in text:
        # What Claude Code writes when it compacts: its summary as a user line, which is no one's words.
        row({"type": "user", "isCompactSummary": True, "isVisibleInTranscriptOnly": True, "uuid": str(uuid.uuid4()),
             "sessionId": session, "message": {"role": "user", "content": "This session is being continued from a previous conversation."}})
        assistant("Compacted.")
    elif text.startswith("rename to "):
        # A name given in the middle of a turn, as a line in the transcript; the turn goes on 5 seconds more.
        row({"type": "custom-title", "customTitle": text[len("rename to "):], "sessionId": session})
        time.sleep(5)
        assistant("Renamed.")
    elif "work long" in text:
        time.sleep(60)
    elif "leave a shell running" in text:
        # Claude Code runs each Bash from its shell snapshot: kilod knows one still runs by that name alone.
        subprocess.Popen(["bash", "-c", "sleep 600; true", os.path.join(here, "shell-snapshots", "snapshot-bash-fake.sh")])
        assistant("Left it running.")
    elif "wait on a shell" in text:
        # A shell in the background whose notice never comes: the turn ends saying it waits on it.
        row({"type": "assistant", "uuid": str(uuid.uuid4()), "message": {"role": "assistant", "model": model or "m", "content": [
            {"type": "tool_use", "id": "t-w", "name": "Bash", "input": {"command": "ci-wait", "description": "Wait for CI", "run_in_background": True}}]}})
        row({"type": "user", "uuid": str(uuid.uuid4()), "toolUseResult": {"stdout": "", "backgroundTaskId": "b-w"}, "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "t-w", "content": "Command running in background with ID: b-w."}]}})
        assistant("Waiting on CI to merge.")
    elif "work in the background" in text:
        # As Claude Code writes it: the shell's start, the turn's end, then the notice, in a turn that says nothing.
        row({"type": "assistant", "uuid": str(uuid.uuid4()), "message": {"role": "assistant", "model": model or "m", "content": [
            {"type": "tool_use", "id": "t-bg", "name": "Bash", "input": {"command": "ci-wait", "description": "Wait for CI", "run_in_background": True}}]}})
        row({"type": "user", "uuid": str(uuid.uuid4()), "toolUseResult": {"stdout": "", "backgroundTaskId": "b-bg"}, "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "t-bg", "content": "Command running in background with ID: b-bg."}]}})
        assistant("Waiting on CI.")

        def notice():
            time.sleep(3)
            row({"type": "user", "uuid": str(uuid.uuid4()), "origin": {"kind": "task-notification"}, "message": {"role": "user", "content":
                 "<task-notification>\n<task-id>b-bg</task-id>\n<status>completed</status>\n</task-notification>"}})
            row({"type": "assistant", "uuid": str(uuid.uuid4()), "isApiErrorMessage": False,
                 "message": {"role": "assistant", "model": "<synthetic>", "content": [{"type": "text", "text": "No response requested."}]}})
            row({"type": "system", "subtype": "turn_duration", "durationMs": 1})
        threading.Thread(target=notice, daemon=True).start()
    elif text.startswith("wait briefly") or text.startswith("wait and stall") or text.startswith("wait and go quiet"):
        # A wait on a shell that ends 2 seconds after the turn. Its notice opens a turn whose first answer Claude Code
        # writes only seconds later (#274): "briefly" goes on and finishes, "stall" says it still waits after a
        # failed wait, "go quiet" never answers.
        name = "briefly" if text.startswith("wait briefly") else "stall" if text.startswith("wait and stall") else "quiet"
        out = os.path.join(here, f"b-{name}.output")
        with open(out, "w") as f:
            f.write("waiting for checks\ngh: HTTP 502 from api.github.com\n\n" if name == "stall" else "all checks passed\n")
        row({"type": "assistant", "uuid": str(uuid.uuid4()), "message": {"role": "assistant", "model": model or "m", "content": [
            {"type": "tool_use", "id": f"t-{name}", "name": "Bash", "input": {"command": "ci-wait", "description": "Wait for CI", "run_in_background": True}}]}})
        row({"type": "user", "uuid": str(uuid.uuid4()), "toolUseResult": {"stdout": "", "backgroundTaskId": f"b-{name}"}, "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": f"t-{name}", "content": f"Command running in background with ID: b-{name}."}]}})
        assistant("Waiting on CI to merge.")

        def notice():
            time.sleep(2)
            code = 1 if name == "stall" else 0
            with lock:
                state["working"] = True
            draw()
            row({"type": "user", "uuid": str(uuid.uuid4()), "origin": {"kind": "task-notification"}, "message": {"role": "user", "content":
                 f"<task-notification>\n<task-id>b-{name}</task-id>\n<output-file>{out}</output-file>\n<status>completed</status>\n"
                 f"<summary>Background command \"Wait for CI\" completed (exit code {code})</summary>\n</task-notification>"}})
            if name == "quiet":
                return
            time.sleep(4 if name == "briefly" else 0.5)
            assistant("CI passed; merged." if name == "briefly" else "CI did not finish; still waiting on CI.")
            row({"type": "system", "subtype": "turn_duration", "durationMs": 1})
            with lock:
                state["working"] = False
            draw()
        threading.Thread(target=notice, daemon=True).start()
    elif text.startswith("call mcp "):
        # As the model would: the server runs under this Claude Code, so kilod sees whose process asks.
        tool, _, given = text[len("call mcp "):].partition(" ")
        server = json.loads(flag("--mcp-config"))["mcpServers"]["kilo"]
        call = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": json.loads(given or "{}")}}
        done = subprocess.run([server["command"], *server["args"]], input=json.dumps(call) + "\n", capture_output=True, text=True)
        record("mcp", json.dumps({"tool": tool, "said": done.stdout.strip() or done.stderr[-500:]}))
        assistant("called")
    elif "meet an odd menu" in text:
        menu(6)
    elif "meet the credits menu" in text and "opus" in (model or ""):
        record("credits", "answered-by-opus")
        assistant("answered")
    elif "meet the credits menu" in text:
        menu(4)
        record("credits", f"menu-{model or 'none'}")
        assistant("Claude stopped here because Fable 5.2 now requires usage credits. Switch models with /model, or send a message to choose again.",
                  error=True, code="consent_unanswered")
    elif "need credits" in text:
        if model == "opus":
            record("credits", "answered-by-opus")
            assistant("ok")
        else:
            record("credits", f"refused-{model or 'none'}")
            assistant("Fable 5.2 requires usage credits. Switch to another model to continue.", error=True)
    elif "hit limit" in text or "quiet limit" in text or "Continue from where" in text:
        if real > time.time():
            record("answers", f"refused-{account}")
            assistant("You've hit your 5-hour limit · resets 5am (UTC)", error=True)
        else:
            record("answers", f"answered-by-{account}")
            assistant("ok")
    else:
        assistant("hi")
        time.sleep(1)
        assistant("All done: the report is here.")
    if copy_name:
        row({"type": "custom-title", "customTitle": copy_name, "sessionId": session})
    row({"type": "system", "subtype": "turn_duration", "durationMs": 1})


def work(text, pictures):
    with lock:
        state["working"] = True
    draw()
    turn(text, pictures)
    while True:
        with lock:
            if not state["queue"]:
                state["working"] = False
                break
            text, pictures = state["queue"].pop(0)
        turn(text, pictures)
    draw()


def submit():
    with lock:
        text, pictures = state["input"].strip(), state["pictures"]
        state["input"], state["pictures"] = "", []
        busy = state["working"]
        if "keep me queued" in text:
            # Typed, and never shown anywhere: as a message lost between the terminal and Claude Code.
            record("queued", json.dumps({"words": text}))
            text, pictures, busy = "", [], True
        elif busy:
            row({"type": "queue-operation", "operation": "enqueue", "content": text})
            state["queue"].append((text, pictures))
    draw()
    if text == "/panel": return menu(5)
    if not busy and (text or pictures):
        threading.Thread(target=work, args=(text, pictures), daemon=True).start()


def dialog_key(key):
    """Up, Down and Enter on the account dialog; the copy is a branch with a session id of its own."""
    global session, copy_name
    with lock:
        last = 2 if state["dialog"] == 1 else 1
        if state["dialog"] == 3:
            if key == "enter": state["dialog"] = 0
        elif key == "up": state["cursor"] = max(0, state["cursor"] - 1)
        elif key == "down": state["cursor"] = min(last, state["cursor"] + 1)
        elif state["dialog"] == 1:
            if state["cursor"] < 2: os._exit(0)
            state["dialog"], state["cursor"] = 2, 1
        elif state["cursor"] == 0:
            state["dialog"], state["cursor"] = 0, 0
            old = session
            session = str(uuid.uuid4())
            # The branch holds the conversation so far: a copy of its transcript.
            if os.path.exists(os.path.join(projects, old + ".jsonl")):
                # Without the name the old one had, as the real one leaves it out (12-15), and with one of its own.
                with open(os.path.join(projects, old + ".jsonl")) as f, open(os.path.join(projects, session + ".jsonl"), "w") as t:
                    t.writelines(l for l in f if '"custom-title"' not in l)
            if copies:
                owner(session, account)
                copy_name = "Branched session (Branch 2)"
                row({"type": "custom-title", "customTitle": copy_name, "sessionId": session})
            write_session()
            record("branched", json.dumps({"session": session}))
        else:
            state["dialog"], state["cursor"] = 1, 0
    draw()


def interrupt():
    if state["dialog"] >= 4: return close_menu()
    with lock:
        if not state["working"]:
            return
        row({"type": "user", "uuid": str(uuid.uuid4()), "message": {"role": "user", "content": [{"type": "text", "text": "[Request interrupted by user]"}]}})


def pasted(text):
    with lock:
        if text.endswith(" ") and text.strip().endswith((".png", ".jpg")) and "\n" not in text:
            state["images"] += 1
            state["pictures"].append(text.strip())
            state["input"] += f"[Image #{state['images']}] "
        else:
            state["input"] += text
    draw()


# Claude Code lives on when its terminal goes (tmux's SIGHUP): only being asked to end ends it.
signal.signal(signal.SIGHUP, signal.SIG_IGN)
signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
write_session()
tty.setraw(0)
os.write(1, b"\x1b[?2004h")
draw()
buffer = b""
while True:
    ready, _, _ = select.select([0], [], [], 0.05)
    if ready:
        try:
            chunk = os.read(0, 65536)
        except OSError:
            chunk = b""
        if not chunk:
            # Its terminal is gone. Claude Code lives on all the same, until it is asked to end.
            while True:
                time.sleep(60)
        buffer += chunk
    while buffer:
        if buffer.startswith(b"\x1b[200~"):
            end = buffer.find(b"\x1b[201~")
            if end < 0:
                break
            pasted(buffer[6:end].decode("utf-8", "replace"))
            buffer = buffer[end + 6:]
        elif buffer[:3] in (b"\x1b[A", b"\x1b[B", b"\x1bOA", b"\x1bOB"):
            dialog_key("up" if buffer[2:3] == b"A" else "down")
            buffer = buffer[3:]
        elif buffer[:1] == b"\x1b":
            if len(buffer) == 1 and ready:
                break
            interrupt()
            buffer = buffer[1:]
        elif buffer[:1] == b"\r":
            buffer = buffer[1:]
            if state["dialog"]:
                dialog_key("enter")
            else:
                submit()
        else:
            with lock:
                state["input"] += buffer[:1].decode("latin-1")
            buffer = buffer[1:]
            draw()
