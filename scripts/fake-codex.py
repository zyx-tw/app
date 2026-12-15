#!/usr/bin/env python3
"""A stand-in for `codex app-server` (JSON-RPC over stdio), for scripts/kilo-tui-codex-check.sh.

It keeps its arguments and every request it gets in FAKE_CODEX_LOG. A message with "quota" in it fails its turn as
Codex does out of quota. FAKE_CODEX_LEAK=1 makes the sandbox probe see a hidden file; FAKE_CODEX_PROFILE names
another permission profile than the one asked for."""
import json, os, sys, threading

log = open(os.environ["FAKE_CODEX_LOG"], "a")
log.write(json.dumps({"argv": sys.argv[1:]}) + "\n"); log.flush()
out = threading.Lock()
turns = [0]


def say(obj):
    with out:
        sys.stdout.write(json.dumps(obj) + "\n"); sys.stdout.flush()


def note(method, **params):
    say({"method": method, "params": {"threadId": "th-1", **params}})


def run_turn(tid, text):
    note("turn/started", turn={"id": tid})
    if "quota" in text:
        note("turn/completed", turn={"id": tid, "status": "failed",
                                     "error": {"message": "You've hit your usage limit.", "codexErrorInfo": "usageLimitExceeded"}})
        return
    item = {"type": "commandExecution", "id": "c" + tid, "command": "ls", "aggregatedOutput": "a\n", "exitCode": 0, "status": "completed"}
    note("item/started", item=item)
    note("item/completed", item=item)
    note("item/completed", item={"type": "agentMessage", "id": "m" + tid, "text": "echo: " + text})
    note("turn/completed", turn={"id": tid, "status": "completed"})


for line in sys.stdin:
    msg = json.loads(line)
    log.write(json.dumps({"method": msg.get("method"), "params": msg.get("params")}) + "\n"); log.flush()
    method, rid, p = msg.get("method"), msg.get("id"), msg.get("params") or {}
    if rid is None:
        continue
    result = {}
    if method == "command/exec":
        result = {"exitCode": 9 if os.environ.get("FAKE_CODEX_LEAK") else 0, "stdout": "", "stderr": ""}
    elif method in ("thread/start", "thread/resume"):
        result = {"thread": {"id": p.get("threadId", "th-1")}, "model": "gpt-fake",
                  "activePermissionProfile": {"id": os.environ.get("FAKE_CODEX_PROFILE", "kilo-tab")}}
    elif method == "turn/start":
        turns[0] += 1
        tid = str(turns[0])
        text = " ".join(i.get("text", "") for i in p.get("input", []))
        say({"id": rid, "result": {"turn": {"id": tid}}})
        threading.Thread(target=run_turn, args=(tid, text)).start()
        continue
    elif method == "account/rateLimits/read":
        result = {"rateLimits": {"primary": {"usedPercent": 100, "windowDurationMins": 10080, "resetsAt": 1900000000}}}
    elif method == "model/list":
        result = {"data": [{"id": "gpt-fake", "model": "gpt-fake", "displayName": "GPT Fake", "description": "",
                            "hidden": False, "supportedReasoningEfforts": [{"reasoningEffort": "medium"}]}]}
    say({"id": rid, "result": result})
