#!/usr/bin/env python3
"""Checks scripts/kilo-tasks against a fake gh and a fake kilod socket, by absolute paths in a new directory:
python3 -I scripts/kilo-tasks-check.py"""
import json, os, socket, subprocess, sys, tempfile, threading, time, uuid

here = os.path.dirname(os.path.abspath(__file__))
work = tempfile.mkdtemp(prefix="kilo-tasks-")
sock, state, projects = work + "/kilo.sock", work + "/state", work + "/projects"
issues_file, gh_fail = work + "/issues.json", work + "/gh-fail"
os.makedirs(projects)

# The fake gh: `search issues` and `issue view` from one JSON file; fails while gh-fail exists.
fake_gh = work + "/gh"
open(fake_gh, "w").write(f"""#!{sys.executable}
import json, os, sys
if os.path.exists({gh_fail!r}):
    sys.exit("gh: offline")
issues = json.load(open({issues_file!r}))
a = sys.argv[1:]
if a[:2] == ["search", "issues"]:
    label = a[a.index("--label") + 1]
    print(json.dumps([dict(i, repository={{"nameWithOwner": i["repo"]}}) for i in issues
                      if i["state"] == "OPEN" and i.get("indexed", True) and label in [l["name"] for l in i["labels"]]]))
elif a[:2] == ["issue", "view"]:
    n, repo = int(a[2]), a[a.index("-R") + 1]
    found = [i for i in issues if i["repo"] == repo and i["number"] == n]
    if not found:
        sys.exit("no such issue")
    print(json.dumps(found[0]))
else:
    sys.exit("fake gh: " + " ".join(a))
""")
os.chmod(fake_gh, 0o755)

# The fake kilod: tabs by id with a status; create, attach (a user message writes the transcript), close, watch,
# notify_home.
tabs, told, briefs = {}, [], {}
server = socket.socket(socket.AF_UNIX)
server.bind(sock)
server.listen(16)


def serve(c):
    f = c.makefile("rw", encoding="utf-8")
    hello = json.loads(f.readline())
    def answer(o):
        f.write(json.dumps(o, ensure_ascii=False) + "\n"); f.flush()
    if hello.get("watch"):
        answer({"type": "kilo_tabs", "tabs": [dict(t, id=i) for i, t in tabs.items()], "running": []})
    elif hello.get("create"):
        i = str(uuid.uuid4())
        tabs[i] = {"status": "Idle", "since": time.time() * 1000, "name": "新 session"}
        answer({"id": i})
    elif "close" in hello:
        answer({"ok": tabs.pop(hello["close"], None) is not None})
    elif "notify_home" in hello:
        told.append(hello["notify_home"]); answer({"ok": True})
    elif "attach" in hello:
        i = hello["attach"]
        if i not in tabs:
            return answer({"type": "zyx_detached", "reason": "missing"})
        answer({"type": "zyx_attached"})
        for line in f:
            m = json.loads(line)
            briefs.setdefault(i, []).append(m["message"]["content"])
            with open(f"{projects}/{i}.jsonl", "a") as t:
                t.write(json.dumps({"type": "user", "message": m["message"]}) + "\n")
    c.close()


def accept():
    while True:
        c, _ = server.accept()
        threading.Thread(target=serve, args=(c,), daemon=True).start()


threading.Thread(target=accept, daemon=True).start()

issues = []


def issue(n, title, labels=("loki",), body="", state="OPEN"):
    issues.append({"repo": "o/r", "number": n, "title": title, "url": f"https://github.com/o/r/issues/{n}",
                   "labels": [{"name": l} for l in labels], "body": body, "state": state,
                   "createdAt": f"2026-12-12T00:00:{n:02d}Z"})


def put():
    json.dump(issues, open(issues_file, "w"))


def find(n):
    return [i for i in issues if i["number"] == n][0]


def kt(*args, **env):
    e = {"HOME": work, "KILO_SOCKET": sock, "GH_BIN": fake_gh, "KILO_TASKS_STATE": state, "KILO_PROJECTS": projects,
         "KILO_TASKS_OWNERS": "o", "KILO_TASKS_MAX": "1", "KILO_TASKS_PER_HOUR": "3", "KILO_TASKS_WAIT": "5",
         "KILO_TASKS_IDLE": "3600", "KILO_TASKS_GRACE": "0", "PATH": "/usr/bin:/bin"}
    e.update({k: str(v) for k, v in env.items()})
    put()
    r = subprocess.run([sys.executable, "-I", here + "/kilo-tasks", *args], capture_output=True, text=True, env=e,
                       timeout=60)
    return r.returncode, r.stdout + r.stderr


def owners():
    try:
        return json.load(open(state + "/state.json"))["owners"]
    except OSError:
        return {}


def line_of(out, n):
    return [l for l in out.splitlines() if f"o/r#{n} " in l][0].split()[0]


failed = 0


def check(name, ok, detail=""):
    global failed
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n     {detail}"))
    failed += not ok


issue(1, "task one")
issue(2, "task two")
code, out = kt("tick")
check("off by default: a tick opens no tab", code == 0 and tabs == {} and owners() == {}, out)
code, out = kt("list")
check("list shows the switch and each task queued", "dispatch off" in out and line_of(out, 1) == "queued"
      and line_of(out, 2) == "queued", out)

kt("on")
code, out = kt("tick")
own = owners()
check("on: the oldest task gets one tab", code == 0 and list(own) == ["o/r#1"] and len(tabs) == 1, out)
tab1 = own.get("o/r#1", {}).get("tab", "")
records = [json.loads(l) for l in open(f"{projects}/{tab1}.jsonl")] if tab1 else []
check("the brief comes first and names the issue, the title after it",
      len(records) == 2 and records[0]["type"] == "user" and "issues/1" in records[0]["message"]["content"]
      and records[1] == {"type": "custom-title", "customTitle": "#1 task one", "sessionId": tab1}, records)
code, out = kt("list")
check("with the limit at 1 the second task waits", line_of(out, 1) == "owned" and line_of(out, 2) == "queued"
      and len(tabs) == 1, out)

# The tab goes away: one read is a kilod restart, two are a loss.
tabs.pop(tab1)
kt("tick", KILO_TASKS_GRACE=60)
code, out = kt("tick", KILO_TASKS_GRACE=60)
check("a tab gone for 2 quick reads keeps its task (a kilod restart)", owners()["o/r#1"]["tab"] == tab1, out)
st = json.load(open(state + "/state.json")); st["owners"]["o/r#1"].update(misses=0); st["owners"]["o/r#1"].pop("missed")
json.dump(st, open(state + "/state.json", "w"))
code, out = kt("tick")
check("a tab gone for one read keeps its task", "o/r#1" in owners() and owners()["o/r#1"]["tab"] == tab1, out)
code, out = kt("tick")
own = owners()
check("gone for 2 reads: the task is queued again and home is told",
      any("issues/1" in t and "排回佇列" in t for t in told), told)
check("and a new tab picks it up", own.get("o/r#1", {}).get("tab") not in (None, tab1) and len(tabs) == 1, own)

# Waiting on the person: the tab is kept, no slot is taken.
find(1)["labels"].append({"name": "waiting-loki"})
code, out = kt("tick")
own = owners()
check("a task waiting on the person keeps its tab and frees the slot",
      len(own) == 2 and line_of(kt("list")[1], 1) == "waiting" and "o/r#2" in own, own)

# The hourly limit: 3 opened, so a new task stays queued even with a slot free.
find(1)["state"] = "CLOSED"
find(2)["state"] = "CLOSED"
issue(3, "task three")
code, out = kt("tick")
check("closed tasks are let go", "o/r#1" not in owners() and "o/r#2" not in owners(), owners())
check("the hourly limit holds a queued task back", "o/r#3" not in owners() and "hourly limit" in out, out)
code, out = kt("tick", KILO_TASKS_PER_HOUR=9)
check("under a higher hourly limit it is opened", "o/r#3" in owners(), out)

# Blocked, held, and GitHub failing.
find(3)["state"] = "CLOSED"
issue(4, "blocker")
issue(5, "blocked", body="Blocked by #4")
issue(6, "held", labels=("loki", "agent:case"))
code, out = kt("list", KILO_TASKS_MAX=0)
check("Blocked by an open issue, and the case table's label, are their own states",
      line_of(out, 5) == "blocked" and "o/r#4" in out.splitlines()[[l.split()[1] for l in out.splitlines()[1:]].index("o/r#5") + 1]
      and line_of(out, 6) == "held", out)
open(gh_fail, "w").close()
before = len(tabs)
code, out = kt("tick", KILO_TASKS_PER_HOUR=9)
check("GitHub failing: the round is unknown and opens nothing", code == 1 and len(tabs) == before
      and "unknown" in out, out)
os.remove(gh_fail)

# The switch: off stops dispatching at once.
kt("off")
code, out = kt("tick", KILO_TASKS_PER_HOUR=9)
check("off: a queued task gets no tab", "o/r#4" not in owners() and len(tabs) <= before, out)

# Failed twice: not dispatched again until retry.
kt("on")
for _ in range(2):
    kt("tick", KILO_TASKS_PER_HOUR=99)
    t = owners().get("o/r#4", {}).get("tab")
    if t:
        tabs.pop(t, None)
        kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=0)
        kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=0)
code, out = kt("list")
check("a task whose tab was lost twice is failed, not dispatched", line_of(out, 4) == "failed"
      and any("不再自動派" in t for t in told), out)
kt("retry", "o/r#4")
code, out = kt("list", KILO_TASKS_MAX=0)
check("retry puts it back in the queue", line_of(out, 4) == "queued", out)

# Idle with the issue open: nudged once, then released.
kt("tick", KILO_TASKS_PER_HOUR=99)
t = owners().get("o/r#4", {}).get("tab")
tabs[t]["since"] = (time.time() - 100) * 1000
kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_IDLE=50)
check("an idle tab with its issue open is nudged once", any("閒置" in b for b in briefs.get(t, [])), briefs.get(t))
kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_IDLE=50)
check("and not twice", sum("閒置" in b for b in briefs.get(t, [])) == 1, briefs.get(t))
time.sleep(1.2)
code, out = kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_IDLE=1, KILO_TASKS_MAX=0)
check("still idle after the nudge: released and home told", "o/r#4" not in owners()
      and any("催過一次" in x for x in told), out)

# claim binds a tab already at work.
tabs["abc"] = {"status": "Working", "since": time.time() * 1000}
kt("claim", "o/r#5", "abc")
code, out = kt("list")
check("claim binds a task to a tab already working on it", line_of(out, 5) == "owned" and "tab abc" in out, out)

# A task just made is not in the search yet: `ask new` names it, and it is read directly.
issue(7, "fresh")
find(7)["indexed"] = False
code, out = kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=9)
check("a new task not yet in the search waits for the index", "o/r#7" not in owners(), out)
code, out = kt("tick", "o/r#7", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=9)
check("named by ask new, it gets a tab at once", "o/r#7" in owners(), out)

# A task that closes: its idle tab is closed too; a busy one is kept until it is idle.
t7 = owners()["o/r#7"]["tab"]
tabs[t7]["status"] = "Working"
find(7)["state"] = "CLOSED"
kt("tick", KILO_TASKS_MAX=0)
check("a closed task's busy tab is kept", t7 in tabs and "o/r#7" in owners())
tabs[t7]["status"] = "Idle"
kt("tick", KILO_TASKS_MAX=0)
check("and closed once idle", t7 not in tabs and "o/r#7" not in owners())

# A made-up task's news stays in a file, never in home: home's words reach the person's phone.
issue(8, "test: made up")
kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=9)
t8 = owners()["o/r#8"]["tab"]
tabs.pop(t8)
before = len(told)
kt("tick", KILO_TASKS_MAX=0)
kt("tick", KILO_TASKS_MAX=0)
log = open(state + "/notices.log").read() if os.path.exists(state + "/notices.log") else ""
check("a test task's requeue is logged, not told to home", len(told) == before and "issues/8" in log, told[before:])

print(f"{'FAILED' if failed else 'passed'}: {failed} failed")
sys.exit(1 if failed else 0)
