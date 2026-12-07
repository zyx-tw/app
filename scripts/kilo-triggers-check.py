#!/usr/bin/env python3
"""Checks the foreman and the StopFailure hook against a fake kilod socket and fake transcripts, with nothing of
the real host: run with `python3 -I scripts/kilo-triggers-check.py` (CI job `triggers`)."""
import json, os, socket, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
work = tempfile.mkdtemp()
SOCK = os.path.join(work, "kilo.sock")
PROJECTS = os.path.join(work, "projects")
STATE = os.path.join(work, "state.json")
os.makedirs(PROJECTS)

tabs, heard = [], []
HOME = "home-0000"


def serve():
    server = socket.socket(socket.AF_UNIX)
    server.bind(SOCK)
    server.listen(8)
    while True:
        conn, _ = server.accept()
        line = conn.makefile().readline()
        ask = json.loads(line)
        heard.append(ask)
        if "home" in ask:
            answer = [{"id": HOME}]
        elif "watch" in ask:
            answer = {"type": "kilo_tabs", "tabs": tabs}
        elif "notify" in ask:
            answer = {"status": 200}
        else:
            answer = {"ok": True}
        conn.sendall((json.dumps(answer) + "\n").encode())
        conn.close()


threading.Thread(target=serve, daemon=True).start()
while not os.path.exists(SOCK):
    time.sleep(0.01)
env = dict(os.environ, KILO_SOCKET=SOCK, KILO_PROJECTS=PROJECTS, KILO_FOREMAN_STATE=STATE)
failed = []


def check(what, ok):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failed.append(what)


def tab(id, status, since=None, name="work"):
    return {"id": id, "status": status, "since": since or time.time() * 1000, "name": name}


def transcript(id, tail, age=0):
    path = os.path.join(PROJECTS, id + ".jsonl")
    with open(path, "w") as f:
        f.write(tail)
    then = time.time() - age
    os.utime(path, (then, then))


def foreman():
    heard.clear()
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-foreman")], env=env, check=True,
                   capture_output=True)
    return [h for h in heard if "notify_home" in h or "notify" in h]


def told(said, words):
    return any(words in (h.get("notify_home") or h.get("notify") or "") for h in said)


# A tab waiting on the person is told on its second look, once.
asked = time.time() * 1000
tabs[:] = [tab(HOME, "Idle"), tab("t1", "Needs you", asked)]
check("a question is not told on the first look", not foreman())
check("it is told on the second", told(foreman(), "等人回答"))
check("and not again on the third", not foreman())

# A tab that says Working but whose transcript ends at a usage limit, or has been quiet for long, is stalled.
transcript("t2", '{"type":"user"}\n{"type":"assistant","message":"You\'ve hit your 5-hour limit"}\n')
transcript("t3", '{"type":"assistant"}\n', age=20 * 60)
transcript("t4", '{"type":"assistant"}\n')
tabs[:] = [tab(HOME, "Idle"), tab("t1", "Needs you", asked), tab("t2", "Working"), tab("t3", "Working"),
           tab("t4", "Working")]
said = foreman()
check("a tab stopped at a limit is told", told(said, "額度用完停住"))
check("a tab quiet for 20 minutes is told", told(said, "20 分鐘沒動"))
check("a tab at work is not", not told(said, "t4"))

# Tabs that go away: one that finished its turn was closed on purpose; one that died on a limit is told.
tabs[:] = [tab(HOME, "Idle"), tab("t1", "Needs you", asked)]
said = foreman()
check("a tab gone on a limit is told", told(said, "id t2"))
check("a tab gone after finishing is not", not told(said, "id t4"))

# Quiet on purpose: a tab whose last tool is a Monitor or a scheduled wakeup, or that waits on a background task.
transcript("t5", '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"x","name":"Monitor","input":{}}]}}\n',
           age=40 * 60)
transcript("t6", '{"type":"user","message":"Next wakeup scheduled for 06:30"}\n', age=40 * 60)
transcript("t7", '{"type":"assistant"}\n', age=40 * 60)
tabs[:] = [tab(HOME, "Idle"), tab("t1", "Needs you", asked), tab("t5", "Working"), tab("t6", "Working"),
           tab("t7", "Waiting on a background task")]
said = foreman()
check("a tab waiting on its Monitor is not told", not told(said, "t5"))
check("a tab with a wakeup scheduled is not told", not told(said, "t6"))
check("a tab Waiting on something is not told", not told(said, "t7"))

# Home itself waiting on the person for long: the person is pushed directly, once.
tabs[:] = [tab(HOME, "Needs you", (time.time() - 16 * 60) * 1000), tab("t1", "Needs you", asked)]
check("home stuck for 16 minutes pushes the person", told(foreman(), "等你回答超過 15 分鐘"))
check("once", not foreman())


def hook(event):
    heard.clear()
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-stopfailure")], env=env, check=True,
                   input=json.dumps(event).encode(), capture_output=True)
    return [h for h in heard if "notify_home" in h or "notify" in h]


tabs[:] = [tab(HOME, "Idle"), tab("t1", "Working")]
said = hook({"session_id": "t1", "error": "overloaded_error", "last_assistant_message": "working on it"})
check("an API error in a work tab tells home", told(said, "分頁 t1") and "notify_home" in said[0])
check("a usage limit is left to kilod", not hook({"session_id": "t1", "error": "rate_limit"}))
check("a run that is no tab of kilod's is not followed up", not hook({"session_id": "elsewhere", "error": "x"}))
said = hook({"session_id": HOME, "error": "authentication_failed"})
check("home's own error pushes the person", said and "notify" in said[0] and "notify_home" not in said[0])
check("words that are not JSON are ignored", (subprocess.run(
    [sys.executable, "-I", os.path.join(HERE, "kilo-stopfailure")], env=env, input=b"nope").returncode == 0))

sys.exit(1 if failed else print("kilo-triggers-check passed"))
