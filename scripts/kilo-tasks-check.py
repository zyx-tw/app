#!/usr/bin/env python3
"""Checks scripts/kilo-tasks against a fake gh and a fake kilod socket, by absolute paths in a new directory:
python3 -I scripts/kilo-tasks-check.py"""
import json, os, re, socket, subprocess, sys, tempfile, threading, time, uuid

here = os.path.dirname(os.path.abspath(__file__))
work = tempfile.mkdtemp(prefix="kilo-tasks-")
sock, state, projects = work + "/kilo.sock", work + "/state", work + "/projects"
issues_file, gh_fail, renames_file = work + "/issues.json", work + "/gh-fail", work + "/renames.json"
os.makedirs(projects)

# The fake gh: `search issues` and `issue view` from one JSON file; fails while gh-fail exists.
pulls_file = work + "/pulls.json"
fake_gh = work + "/gh"
open(fake_gh, "w").write(f"""#!{sys.executable}
import json, os, sys
if os.path.exists({gh_fail!r}):
    sys.exit("gh: offline")
issues = json.load(open({issues_file!r}))
a = sys.argv[1:]
# A renamed repository: GitHub answers its old name with the new one, in every URL it gives (issue #414).
renames = json.load(open({renames_file!r})) if os.path.exists({renames_file!r}) else {{}}
if "-R" in a:
    a[a.index("-R") + 1] = renames.get(a[a.index("-R") + 1], a[a.index("-R") + 1])
def save():
    json.dump(issues, open({issues_file!r}, "w"))
def one():
    n, repo = int(a[2]), a[a.index("-R") + 1]
    return [i for i in issues if i["repo"] == repo and i["number"] == n][0]
if a[:2] == ["search", "issues"] and a[a.index("--state") + 1] == "closed":
    label = a[a.index("--label") + 1]
    print(json.dumps([dict(i, repository={{"nameWithOwner": i["repo"]}}) for i in issues
                      if i["state"] == "CLOSED" and i.get("closedAt") and label in [l["name"] for l in i["labels"]]]))
elif a[:2] == ["search", "issues"]:
    label = a[a.index("--label") + 1]
    # stale: closed, but the search index still lists it as open
    print(json.dumps([dict(i, repository={{"nameWithOwner": i["repo"]}}) for i in issues
                      if (i["state"] == "OPEN" or i.get("stale")) and i.get("indexed", True)
                      and label in [l["name"] for l in i["labels"]]]))
elif a[:2] == ["label", "create"]:
    pass
elif a[:2] == ["issue", "create"]:
    repo = a[a.index("-R") + 1]
    n = max([i["number"] for i in issues] + [0]) + 1
    issues.append({{"repo": repo, "number": n, "title": a[a.index("--title") + 1], "body": a[a.index("--body") + 1],
                   "url": f"https://github.com/{{repo}}/issues/{{n}}", "state": "OPEN", "createdAt": "2026-12-13T00:00:00Z",
                   "labels": [{{"name": l}} for l in a[a.index("--label") + 1].split(",")]}})
    save(); print(issues[-1]["url"])
elif a[:2] == ["issue", "comment"]:
    i = one(); i.setdefault("comments", []).append(a[a.index("--body") + 1]); save()
elif a[:2] == ["issue", "close"]:
    import time
    i = one(); i["state"] = "CLOSED"; i["stateReason"] = a[a.index("--reason") + 1].upper().replace(" ", "_")
    i["closedAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()); save()
elif a[:2] == ["issue", "reopen"]:
    one()["state"] = "OPEN"; save()
elif a[:2] == ["issue", "edit"]:
    one()["labels"].append({{"name": a[a.index("--add-label") + 1]}}); save()
elif a[0] == "api" and "/timeline" in a[1]:
    # An issue's timeline: each pull request in its "prs" names it, and one plain issue does too.
    found = [i for i in issues if f"repos/{{i['repo']}}/issues/{{i['number']}}/timeline" == a[1].split("?")[0]]
    prs = found[0].get("prs", []) if found and "page=1" in a[1] else []
    print(json.dumps([{{"event": "cross-referenced", "source": {{"issue": {{"number": p["number"],
                       "repository": {{"full_name": "o/r"}},
                       "pull_request": {{"merged_at": "2026-12-21T00:00:00Z" if p.get("merged", True) else None}}}}}}}}
                      for p in prs] + [{{"event": "cross-referenced", "source": {{"issue": {{"number": 9,
                       "repository": {{"full_name": "o/other"}}}}}}}}] if found and "page=1" in a[1] else []))
elif a[:2] == ["pr", "list"]:
    print(json.dumps([p for p in json.load(open({pulls_file!r})) if p["headRefName"] == a[a.index("--head") + 1]]))
elif a[:2] == ["pr", "view"]:
    p = [p for i in issues for p in i.get("prs", []) if p["number"] == int(a[2])][0]
    print(json.dumps({{"state": "MERGED" if p.get("merged", True) else "OPEN", "files": [{{"path": f}} for f in p["files"]],
                      "changedFiles": len(p["files"]),
                      "statusCheckRollup": [{{"__typename": "CheckRun", "name": c, "conclusion": v}}
                                            for c, v in p["checks"].items()]}}))
elif a[:2] == ["issue", "view"]:
    n, repo = int(a[2]), a[a.index("-R") + 1]
    found = [i for i in issues if i["repo"] == repo and i["number"] == n]
    if not found:
        sys.exit(f"GraphQL: Could not resolve to an issue or pull request with the number of {{n}}. (repository.issue)")
    i = dict(found[0])
    i["comments"] = [{{"body": b}} for b in i.get("comments", [])]
    i.setdefault("stateReason", "COMPLETED" if i["state"] == "CLOSED" else None)
    i.setdefault("closedByPullRequestsReferences", [])
    print(json.dumps(i))
else:
    sys.exit("fake gh: " + " ".join(a))
""")
os.chmod(fake_gh, 0o755)

# The fake kilod: tabs by id with a status; create, attach (a user message writes the transcript), close, watch,
# notify_home.
tabs, told, briefs, reports = {}, [], {}, []
me = []  # who `whoami` says the caller is; empty: a kilod from before it
creates, old_kilod = [], []  # every create asked; old_kilod non-empty: a kilod that knows no engines
HOME = "00000000-0000-4000-8000-000000000000"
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
        creates.append(hello)
        if hello.get("engine") and not old_kilod:
            tabs[i]["engine"] = hello["engine"]
            answer({"id": i, "engine": hello["engine"]})
        else:
            answer({"id": i})
    elif "close" in hello:
        answer({"ok": tabs.pop(hello["close"], None) is not None})
    elif hello.get("whoami"):
        answer({"id": me[0], "home": me[0] == HOME} if me else {"type": "zyx_detached", "reason": "missing"})
    elif hello.get("home"):
        answer([{"id": HOME, "status": "Idle"}])
    elif "report" in hello:
        reports.append(hello["report"]); answer({"ok": True})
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
    assert not [i for i in issues if i["repo"] == "o/r" and i["number"] == n], f"o/r#{n} is there already"
    issues.append({"repo": "o/r", "number": n, "title": title, "url": f"https://github.com/o/r/issues/{n}",
                   "labels": [{"name": l} for l in labels], "body": body, "state": state,
                   "createdAt": f"2026-12-12T00:{n // 60:02d}:{n % 60:02d}Z"})


def put():
    json.dump(issues, open(issues_file, "w"))


def close(n):
    """Closed as task_done does it: with the evidence comment."""
    find(n)["state"] = "CLOSED"
    find(n).setdefault("comments", []).append("**Done.** <!-- kilo:done -->")


def find(n):
    return [i for i in issues if i["number"] == n][0]


def meminfo(available_mb, swap_mb):
    """A made-up /proc/meminfo for the memory gate."""
    path = os.path.join(work, f"meminfo-{available_mb}-{swap_mb}")
    with open(path, "w") as out:
        out.write(f"MemTotal: 16777216 kB\nMemAvailable: {available_mb * 1024} kB\nSwapFree: {swap_mb * 1024} kB\n")
    return path


def loadavg(one):
    path = os.path.join(work, f"loadavg-{one}")
    with open(path, "w") as out:
        out.write(f"{one} 1.00 1.00 2/300 12345\n")
    return path


# The fake MacBook: ssh runs kilo-workbench here, on a folder of its own, with a fake xcrun whose simulators are a
# JSON file; it is away (ssh fails) while wb-away exists.
wb_root, wb_sims, wb_away, wb_calls = work + "/wb", work + "/sims.json", work + "/wb-away", work + "/wb-calls"
json.dump({"devices": {}}, open(wb_sims, "w"))
fake_xcrun = work + "/xcrun"
open(fake_xcrun, "w").write(f"""#!{sys.executable}
import json, sys
a, sims = sys.argv[1:], json.load(open({wb_sims!r}))
open({wb_calls!r}, "a").write(" ".join(a) + "\\n")
if a[:3] == ["simctl", "list", "devices"]:
    print(json.dumps(sims))
elif a[:2] == ["simctl", "delete"]:
    for devices in sims["devices"].values():
        devices[:] = [d for d in devices if d["udid"] != a[2]]
    json.dump(sims, open({wb_sims!r}, "w"))
""")
fake_ssh = work + "/ssh"
open(fake_ssh, "w").write(f"""#!{sys.executable}
import os, subprocess, sys
if os.path.exists({wb_away!r}):
    sys.exit("ssh: connect to host wb: Operation timed out")
a = sys.argv[1:]
while a and a[0] == "-o":
    a = a[2:]
assert a[0] == "wb" and a[1] == "kilo-workbench", a
env = dict(os.environ, KILO_WORKBENCH_ROOT={wb_root!r}, XCRUN={fake_xcrun!r})
sys.exit(subprocess.run([sys.executable, "-I", {here + "/kilo-workbench"!r}, *a[2:]], env=env).returncode)
""")
for f in (fake_xcrun, fake_ssh):
    os.chmod(f, 0o755)


def settle():
    """Waits for the tick a new task starts in the background (new_task): it reads and writes the same state, so a
    check that goes on beside it sees its tick or not by chance (issue #457). It is known by its environment."""
    mine, until = f"KILO_TASKS_STATE={state}".encode(), time.time() + 60
    while time.time() < until:
        for pid in filter(str.isdigit, os.listdir("/proc")):
            try:
                if mine in open(f"/proc/{pid}/environ", "rb").read().split(b"\0"):
                    break
            except OSError:  # it ended, or it is another user's
                pass
        else:
            return
        time.sleep(0.02)
    raise TimeoutError("a background tick still runs after 60 s")


def kt(*args, **env):
    e = {"KILO_MEMINFO": meminfo(8000, 8000), "KILO_LOADAVG": loadavg(0.5), "KILO_TASKS_CORES": "6", "HOME": work, "KILO_SOCKET": sock, "GH_BIN": fake_gh, "KILO_TASKS_STATE": state, "KILO_PROJECTS": projects,
         "KILO_TASKS_OWNERS": "o", "KILO_TASKS_MAX": "1", "KILO_TASKS_PER_HOUR": "3", "KILO_TASKS_WAIT": "5",
         "KILO_TASKS_IDLE": "3600", "KILO_TASKS_GRACE": "0", "PATH": "/usr/bin:/bin", "SSH_BIN": fake_ssh,
         "KILO_WORKBENCH": "wb", "KILO_WORKBENCH_BIN": "kilo-workbench"}
    e.update({k: str(v) for k, v in env.items()})
    put()
    try:
        r = subprocess.run([sys.executable, "-I", here + "/kilo-tasks", *args], capture_output=True, text=True, env=e,
                       timeout=60)
        settle()
    finally:
        issues[:] = json.load(open(issues_file))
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
check("the brief keeps site details out of public repos (backlog#49)",
      bool(records) and "zyx-tw/ops" in records[0]["message"]["content"]
      and "現場細節不進公開 repo" in records[0]["message"]["content"])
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
close(1)
close(2)
issue(3, "task three")
code, out = kt("tick")
check("closed tasks are let go", "o/r#1" not in owners() and "o/r#2" not in owners(), owners())
check("the hourly limit holds a queued task back", "o/r#3" not in owners() and "hourly limit" in out, out)
# The memory gate: MemAvailable must stay over KILO_TASKS_MEM_MB after a tab, and swap free over KILO_TASKS_SWAP_MB.
code, out = kt("tick", KILO_TASKS_PER_HOUR=9, KILO_MEMINFO=meminfo(1500, 8000))
check("too little memory available holds a queued task back", "o/r#3" not in owners() and "memory:" in out, out)
code, out = kt("tick", KILO_TASKS_PER_HOUR=9, KILO_MEMINFO=meminfo(8000, 500))
check("too little swap free holds it back", "o/r#3" not in owners() and "swap free" in out, out)
code, out = kt("tick", KILO_TASKS_PER_HOUR=9, KILO_MEMINFO=os.path.join(work, "no-such-meminfo"))
check("an unreadable meminfo opens nothing", "o/r#3" not in owners() and "memory unknown" in out, out)
code, out = kt("tick", KILO_TASKS_PER_HOUR=9, KILO_LOADAVG=loadavg(6.5))
check("a load over 1 per core holds it back", "o/r#3" not in owners() and "load: 6.5 over 6" in out, out)
code, out = kt("list", KILO_TASKS_MAX=0, KILO_MEMINFO=meminfo(1500, 8000))
check("list shows the memory", "memory 1500 MB available" in out, out)
code, out = kt("tick", KILO_TASKS_PER_HOUR=9, KILO_MEMINFO=meminfo(1900, 8000))
check("with enough memory it is opened", "o/r#3" in owners(), out)

# Blocked, held, and GitHub failing.
close(3)
issue(4, "blocker")
issue(5, "blocked", body="Blocked by #4")
issue(6, "held", labels=("loki", "agent:case"))
code, out = kt("list", KILO_TASKS_MAX=0)
check("Blocked by an open issue, and the case table's label, are their own states",
      line_of(out, 5) == "blocked" and "o/r#4" in out.splitlines()[[l.split()[1] for l in out.splitlines()[1:]].index("o/r#5") + 1]
      and line_of(out, 6) == "held", out)
issue(97, "dated", body="Codex is out.\nBlocked until 2099-01-01 03:18")
issue(98, "past", body="Blocked until 2020-01-01")
issue(99, "bad date", body="Blocked until 2099-13-40")
code, out = kt("list", KILO_TASKS_MAX=0)
check("Blocked until a time ahead is blocked; a past or impossible date is queued",
      line_of(out, 97) == "blocked" and "until 2099-01-01 03:18" in out
      and line_of(out, 98) == "queued" and line_of(out, 99) == "queued", out)
close(97)
close(98)
close(99)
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
close(7)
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

# The kilo MCP server: what each caller may do, and each tool's own rules.
def mcp(tab, *calls, **env):
    e = {"HOME": work, "KILO_SOCKET": sock, "GH_BIN": fake_gh, "KILO_TASKS_STATE": state, "KILO_PROJECTS": projects,
         "KILO_TASKS_OWNERS": "o", "KILO_TASKS_WAIT": "5", "PATH": "/usr/bin:/bin",
         "KILO_MEMINFO": meminfo(8000, 8000), "KILO_LOADAVG": loadavg(0.5), "KILO_TASKS_CORES": "6"}
    if tab:
        e["KILO_TAB_ID"] = tab
    e.update({k: str(v) for k, v in env.items()})
    lines = [{"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
             {"jsonrpc": "2.0", "method": "notifications/initialized"},
             {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}]
    lines += [{"jsonrpc": "2.0", "id": 2 + n, "method": "tools/call", "params": {"name": c[0], "arguments": c[1]}}
              for n, c in enumerate(calls)]
    put()
    try:
        r = subprocess.run([sys.executable, "-I", here + "/kilo-tasks", "mcp"], input="".join(json.dumps(l) + "\n" for l in lines),
                           capture_output=True, text=True, env=e, timeout=120)
        settle()
    finally:
        issues[:] = json.load(open(issues_file))
    out = [json.loads(l) for l in r.stdout.splitlines()]
    return out[1]["result"]["tools"], [(o["result"]["isError"], o["result"]["content"][0]["text"]) for o in out[2:]]


tools, said = mcp(HOME)
check("the kilo MCP server lists its 11 tools", sorted(t["name"] for t in tools) == sorted(
    ["task_new", "task_list", "task_wait", "task_done", "tab_list", "tab_open", "tab_send", "tab_close",
     "promise_add", "promise_list", "promise_cancel"]), [t["name"] for t in tools])
check("every kilo tool has a title, both hints and refuses extra arguments", all(
    t.get("title") and isinstance(t["annotations"].get("readOnlyHint"), bool)
    and isinstance(t["annotations"].get("destructiveHint"), bool) and t["inputSchema"].get("additionalProperties") is False
    for t in tools), [t["name"] for t in tools if not t.get("title")])


# The MCP standard (zyx1121/backlog#120): both protocol eras over one pipe, an unknown version never echoed.
def raw(*lines):
    e = {"HOME": work, "KILO_SOCKET": sock, "GH_BIN": fake_gh, "KILO_TASKS_STATE": state, "KILO_PROJECTS": projects,
         "KILO_TAB_ID": HOME, "PATH": "/usr/bin:/bin"}
    r = subprocess.run([sys.executable, "-I", here + "/kilo-tasks", "mcp"], input="".join(json.dumps(l) + "\n" for l in lines),
                       capture_output=True, text=True, env=e, timeout=60)
    return {o["id"]: o for o in map(json.loads, r.stdout.splitlines())}


META = {"io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientInfo": {"name": "c", "version": "1"},
        "io.modelcontextprotocol/clientCapabilities": {}}
got = raw({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "1999-01-01"}},
          {"jsonrpc": "2.0", "id": 2, "method": "server/discover", "params": {"_meta": META}},
          {"jsonrpc": "2.0", "id": 3, "method": "tools/list", "params": {"_meta": dict(META, **{"io.modelcontextprotocol/protocolVersion": "2099-01-01"})}},
          {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "no_such_tool", "arguments": {}}},
          {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"_meta": META, "name": "promise_list", "arguments": {"extra": 1}}},
          {"jsonrpc": "2.0", "id": 6, "method": "tools/list", "params": {"_meta": META}})
check("an unknown initialize version is answered with ours, not echoed", got[1]["result"]["protocolVersion"] == "2025-11-25", got[1])
check("server/discover offers 2026-07-28", got[2]["result"]["supportedVersions"] == ["2026-07-28"], got[2])
check("an unknown modern version is -32022", got[3]["error"]["code"] == -32022, got[3])
check("an unknown tool is a JSON-RPC error", got[4]["error"]["code"] == -32602, got[4])
check("an extra argument is refused", got[5]["result"]["isError"] is True and "extra" in got[5]["result"]["content"][0]["text"], got[5])
check("a modern tools/list carries resultType, ttlMs and cacheScope",
      {"resultType", "ttlMs", "cacheScope"} <= set(got[6]["result"]) and len(got[6]["result"]["tools"]) == 11, got[6])
issue(20, "fix the report page")
issue(21, "iOS: the drawer layout")
tabs["w1"] = {"status": "Working", "since": time.time() * 1000}
tabs["w2"] = {"status": "Working", "since": time.time() * 1000}
kt("claim", "o/r#20", "w1")
kt("claim", "o/r#21", "w2")
_, said = mcp("w1", ("tab_open", {"title": "x", "brief": "do something long enough to pass"}),
              ("tab_close", {"tab": "w2"}), ("task_done", {"task": "o/r#21", "ran": "ran it on kilo", "saw": "it works fine"}))
check("a work tab cannot open or close tabs, nor close another tab's task",
      all(e for e, _ in said) and "only home" in said[0][1] and "own task" in said[2][1] and "w2" in tabs, said)
_, said = mcp("w1", ("task_done", {"ran": "tests", "saw": "green"}))
check("task_done without evidence is refused, and the issue stays open",
      said[0][0] and "evidence" in said[0][1] and find(20)["state"] == "OPEN", said)
_, said = mcp("w1", ("task_done", {"ran": "pw open https://x.zyx.tw/report on sandbox", "saw": "the report page lists 3 rows"}))
check("with evidence it comments, closes the issue and tells home as the tab",
      not said[0][0] and find(20)["state"] == "CLOSED" and "kilo:done" in find(20)["comments"][-1]
      and "3 rows" in find(20)["comments"][-1] and any("o/r/issues/20" in r for r in reports), said)
_, said = mcp("w2", ("task_done", {"ran": "ran the iOS simulator on the Mac", "saw": "the drawer slides in from the right"}))
check("iOS layout work is refused without a real device", said[0][0] and "real device" in said[0][1], said)
_, said = mcp("w2", ("task_wait", {"why": "Loki picks the drawer width: 320 or 360 pt"}))
check("task_wait labels it waiting-loki with the sentence, and tells home",
      not said[0][0] and "waiting-loki" in [l["name"] for l in find(21)["labels"]]
      and "360 pt" in find(21)["comments"][-1] and any("360 pt" in r for r in reports), said)
_, said = mcp("w2", ("task_done", {"ran": "opened Kilo on the iPhone 16 (real device)", "saw": "the drawer slides in, 320 pt",
                                   "real_device": True}))
check("and it closes once checked on a real device", not said[0][0] and find(21)["state"] == "CLOSED", said)
# A task whose merged pull requests change tests alone, with green checks, needs no real device (issue #440).
GREEN = {"ios": "SUCCESS", "check": "SUCCESS", "passed": "SKIPPED"}
issue(23, "Flaky UI test: iOS reply test")
find(23)["prs"] = [{"number": 101, "files": ["ZyxUITests/ReplyTests.swift", "Tests/ZyxKitTests/fixtures/a.json"],
                    "checks": GREEN}, {"number": 102, "files": ["ZyxApp/Chat.swift"], "checks": GREEN, "merged": False}]
issue(24, "iOS: a test and a fix")
find(24)["prs"] = [{"number": 103, "files": ["ZyxUITests/ReplyTests.swift", "ZyxApp/Chat.swift"], "checks": GREEN}]
issue(25, "iOS: a test with a red check")
find(25)["prs"] = [{"number": 104, "files": ["ZyxUITests/ReplyTests.swift"], "checks": dict(GREEN, ios="FAILURE")}]
issue(26, "iOS: no pull request yet")
SIM = {"ran": "ran the UI test 3 times in CI's simulator", "saw": "it passed each time"}
for n, tab in ((23, "w3"), (24, "w4"), (25, "w5"), (26, "w6")):
    tabs[tab] = {"status": "Working", "since": time.time() * 1000}
    kt("claim", f"o/r#{n}", tab)
said = {n: mcp(tab, ("task_done", SIM))[1][0] for n, tab in ((24, "w4"), (25, "w5"), (26, "w6"))}
check("iOS work is refused without a real device when a merged PR changes an app file, a check is red, or no PR",
      all(e and "real device" in m for e, m in said.values())
      and all(find(n)["state"] == "OPEN" for n in (24, 25, 26)), said)
_, said = mcp("w3", ("task_done", SIM))
check("and closes without one when its merged PRs change test files alone, with green checks (an open PR aside)",
      not said[0][0] and find(23)["state"] == "CLOSED" and "o/r#101 changed test files alone" in find(23)["comments"][-1],
      said)
for n, tab in ((24, "w4"), (25, "w5"), (26, "w6")):  # out of the way of the slots below
    close(n)
for tab in ("w3", "w4", "w5", "w6"):
    tabs.pop(tab)
put()
issue(22, "a task home binds")
before = set(tabs)
_, said = mcp(HOME, ("tab_open", {"title": "#22 a task home binds", "brief": "Work on o/r#22: the whole job is here.",
                                  "task": "o/r#22"}))
new = (set(tabs) - before).pop() if set(tabs) - before else ""
records = [json.loads(l) for l in open(f"{projects}/{new}.jsonl")] if new else []
check("home opens a tab with a brief, then its title, bound to the task",
      not said[0][0] and owners().get("o/r#22", {}).get("tab") == new and records[0]["type"] == "user"
      and records[-1]["customTitle"] == "#22 a task home binds", said)
_, said = mcp(HOME, ("tab_close", {"tab": new}), ("tab_close", {"tab": HOME}))
check("home closes it, the task goes back to the queue, and home itself is never closed",
      not said[0][0] and new not in tabs and "o/r#22" not in owners() and said[1][0], said)
_, said = mcp(HOME, *[("tab_open", {"title": f"t{n}", "brief": "a brief that is long enough"}) for n in range(3)],
              KILO_TABS_PER_HOUR=2)
check("tabs opened by hand have an hourly limit (1 already this hour, so 1 more)",
      [e for e, _ in said] == [False, True, True] and "in the last hour" in said[-1][1], said)
_, said = mcp("w9", ("task_new", {"repo": "zyx1121/x", "title": "a follow-up", "name": "後續：補上說明"}))
made = [i for i in issues if i["repo"] == "zyx1121/x"]
check("task_new files it with loki, and agent:hold where the night shift looks",
      not said[0][0] and made and {"loki", "agent:hold"} == {l["name"] for l in made[0]["labels"]}, said)

# A closed task the search still lists is never dispatched: the issue itself is read first.
issue(27, "closed but still indexed", state="CLOSED")
find(27)["stale"] = True
kt("on")
code, out = kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=99)
check("a task closed but still in the search gets no tab", "o/r#27" not in owners()
      and not any("issues/27" in w for said in briefs.values() for w in said), (out, owners()))

# A stopped tab whose task is queued again is closed: one task never holds 2 tabs.
issue(28, "stops")
tabs["s1"] = {"status": "Stopped", "since": time.time() * 1000}
kt("claim", "o/r#28", "s1")
kt("tick", KILO_TASKS_MAX=0)
kt("tick", KILO_TASKS_MAX=0)
check("a stopped tab is closed when its task goes back to the queue", "s1" not in tabs and "o/r#28" not in owners())

# A bound task closed while the search still lists it: its lost or idle tab is no failure and no news (issue #459).
issue(33, "closed, its tab gone")
issue(34, "closed, its tab idle after the nudge")
tabs["g1"] = {"status": "Working", "since": time.time() * 1000}
tabs["g2"] = {"status": "Idle", "since": (time.time() - 100) * 1000}
kt("claim", "o/r#33", "g1")
kt("claim", "o/r#34", "g2")
st = json.load(open(state + "/state.json"))
st["owners"]["o/r#34"]["nudged"] = time.time() - 60  # nudged long enough ago to be released, with no wait here
json.dump(st, open(state + "/state.json", "w"))
for n in (33, 34):
    close(n)
    find(n)["stale"] = True
tabs.pop("g1")
before, outs = len(told), ""
for _ in range(2):
    outs += kt("tick", KILO_TASKS_MAX=0, KILO_TASKS_IDLE=50)[1]
fails = json.load(open(state + "/state.json"))["fails"]
for n, how in ((33, "gone"), (34, "idle after its nudge")):
    check(f"closed but still in the search, its tab {how}: done, no failure counted, home not told",
          f"o/r#{n}" not in owners() and f"o/r#{n}" not in fails
          and not any(f"issues/{n}" in t for t in told[before:]), (outs, fails, told[before:]))
check("and the idle tab of the closed task is closed", "g2" not in tabs, outs)
for n in (33, 34):
    find(n)["stale"] = False

# A change of account gives a tab a new conversation id, which kilod lists with the ones before it as `was` (#293).
issue(29, "moves to another account")
tabs["m1"] = {"status": "Working", "since": time.time() * 1000, "was": []}
kt("claim", "o/r#29", "m1")
told.clear()
was = tabs.pop("m1"); tabs["m2"] = dict(was, was=["m1"])
_, said = mcp("", ("task_done", {"ran": "x", "saw": "y"}))
check("with a kilod from before whoami, a caller of no tab has no task", said[0][0], said)
me[:] = ["m2"]
_, said = mcp("", ("task_done", {"ran": "x", "saw": "y"}), ("tab_open", {"title": "x", "brief": "long enough to be a brief"}))
check("a tab just moved is still its task's, before any tick: only the evidence is refused, and it is not home",
      "evidence" in said[0][1] and "only home" in said[1][1], said)
check("list names the tab by its id now", "tab m2 Working" in kt("list")[1], kt("list")[1])
briefs.clear()
for _ in range(3):
    kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=99)
kept = json.load(open(state + "/state.json"))
check("the tick binds the task to the same tab: no loss counted, none told, no second tab",
      kept["owners"]["o/r#29"]["tab"] == "m2" and not kept["fails"].get("o/r#29") and told == []
      and not any("issues/29" in w for said in briefs.values() for w in said),
      (kept["owners"], kept["fails"], told))
me[:] = [HOME]
briefs.clear()
_, said = mcp("", ("tab_send", {"tab": "m1", "words": "go on"}), ("tab_list", {}))
check("home reaches it by the id it knew", not said[0][0] and briefs.get("m2") == ["go on"]
      and [t["task"] for t in json.loads(said[1][1]) if t["id"] == "m2"] == ["o/r#29"], said)
_, said = mcp("", ("tab_close", {"tab": "m1"}))
check("and closes it by that id, its task back in the queue", not said[0][0] and "m2" not in tabs
      and "o/r#29" not in owners(), said)
me.clear()
find(29)["state"] = "CLOSED"
find(29).setdefault("comments", []).append("<!-- kilo:done -->")

# Promises: kept on disk, told to home when due, let go only once kilod took them.
import datetime
later = (datetime.datetime.now() + datetime.timedelta(days=3)).strftime("%Y-%m-%d %H:%M")
_, said = mcp("w9", ("promise_add", {"at": "2020-01-01 10:00", "what": "check the npm downloads"}),
              ("promise_add", {"at": later, "what": "check the npm downloads of shop and movies"}),
              ("promise_add", {"at": later, "what": "test: a made-up promise"}),
              ("promise_list", {}), ("task_list", {}))
check("a promise in the past is refused; one later is kept and listed, also in task_list",
      said[0][0] and not said[1][0] and "p1" in said[1][1] and "npm downloads of shop" in said[3][1]
      and json.loads(said[4][1])["promises"][0]["id"] == "p1", said)
_, said = mcp("w9", ("promise_cancel", {"id": "p9"}), ("promise_cancel", {"id": "p2"}))
check("a promise is cancelled by its id", said[0][0] and not said[1][0]
      and [p["id"] for p in json.load(open(state + "/promises.json"))] == ["p1"], said)
st = json.load(open(state + "/promises.json"))
st[0]["at"] = time.time() - 30
json.dump(st, open(state + "/promises.json", "w"))
before = len(told)
open(gh_fail, "w").close()
kt("tick")
os.remove(gh_fail)
check("a due promise reaches home even while GitHub fails, and is let go",
      any("npm downloads of shop" in t for t in told[before:]) and json.load(open(state + "/promises.json")) == [],
      told[before:])
code, out = kt("promise", "add", later, "test: one more made-up promise")
pid = out.split()[1]
st = json.load(open(state + "/promises.json")); st[0]["at"] = time.time() - 30
json.dump(st, open(state + "/promises.json", "w"))
before = len(told)
kt("tick")
check("a test promise goes to the log, not home", len(told) == before and "one more made-up" in open(state + "/notices.log").read())

# A bound task closed outside task_done: no evidence, so it is opened again and its tab told; a PR or not planned stands.
issue(30, "closed by hand")
tabs["c1"] = {"status": "Idle", "since": time.time() * 1000}
kt("claim", "o/r#30", "c1")
find(30)["state"] = "CLOSED"
kt("tick", KILO_TASKS_MAX=0)
check("closed as completed with no evidence: reopened, explained, and the tab told",
      find(30)["state"] == "OPEN" and "task_done" in find(30)["comments"][-1]
      and any("task_done" in b for b in briefs.get("c1", [])) and "o/r#30" in owners(), find(30))
find(30)["state"] = "CLOSED"
find(30)["closedByPullRequestsReferences"] = [{"number": 7}]
kt("tick", KILO_TASKS_MAX=0)
check("closed by a pull request: it stands", find(30)["state"] == "CLOSED" and "o/r#30" not in owners())
issue(31, "dropped")
tabs["c2"] = {"status": "Idle", "since": time.time() * 1000}
kt("claim", "o/r#31", "c2")
find(31)["state"], find(31)["stateReason"] = "CLOSED", "NOT_PLANNED"
kt("tick", KILO_TASKS_MAX=0)
check("closed as not planned: it stands", find(31)["state"] == "CLOSED" and "o/r#31" not in owners())
issue(32, "closed again and again")
tabs["c3"] = {"status": "Working", "since": time.time() * 1000}
kt("claim", "o/r#32", "c3")
for _ in range(3):
    find(32)["state"] = "CLOSED"
    kt("tick", KILO_TASKS_MAX=0)
check("after 2 reopens the third close stands and home is told",
      find(32)["state"] == "CLOSED" and any("不再重開" in t for t in told), told[-2:])

# The board, what the phone and the Mac read: written by each tick, and at once by task_wait and task_done.
def board():
    return json.load(open(state + "/board.json"))


def states():
    return {t["key"]: t["state"] for t in board()["tasks"]}


issue(40, "a queued task")
issue(41, "a task waiting", labels=("loki", "waiting-loki"))
issue(42, "iOS: a task at work")
tabs["b1"] = {"status": "Working", "since": time.time() * 1000}
kt("claim", "o/r#42", "b1")
kt("tick", KILO_TASKS_MAX=0)
check("a tick writes the board: each open task with its state and tab",
      states().get("o/r#40") == "queued" and states().get("o/r#41") == "waiting" and states().get("o/r#42") == "owned"
      and [t["tab"] for t in board()["tasks"] if t["key"] == "o/r#42"] == ["b1"], board()["tasks"])
check("and the tasks closed today, by task_done", any(d["key"] == "o/r#21" for d in board()["done"]), board()["done"])
mcp("b1", ("task_wait", {"why": "Loki looks at the screenshots"}))
check("task_wait shows on the board at once", states().get("o/r#42") == "waiting", states())
# The search index lags: the label is not in it yet, the tab still owns it.
find(42)["labels"] = [{"name": "loki"}]
kt("tick", KILO_TASKS_MAX=0)
check("and stays waiting while the search index lags", states().get("o/r#42") == "waiting", states())
_, said = mcp("b1", ("task_done", {"ran": "opened zyx on the iPhone Air (real device)", "saw": "the drawer lists 3 tasks",
                                   "real_device": True}))
check("task_done takes it off the board and into today's done at once",
      "o/r#42" not in states() and board()["done"][0]["key"] == "o/r#42", (said, board()))
find(42)["stale"] = True
kt("tick", KILO_TASKS_MAX=0)
check("a task closed but still in the search stays off the open list", "o/r#42" not in states()
      and any(d["key"] == "o/r#42" for d in board()["done"]), board())
last = board()
open(gh_fail, "w").close()
kt("tick", KILO_TASKS_MAX=0)
os.remove(gh_fail)
check("a round GitHub fails keeps the last board", board() == last)

# Names: each task gets a short Chinese one, once, from the model (a fake here), kept in names.json.
namer, namer_log, namer_fail = work + "/namer", work + "/namer.log", work + "/namer-fail"
namer_race = work + "/namer-race"
open(namer, "w").write(f"""#!{sys.executable}
import json, os, re, sys
text = sys.stdin.read()
open({namer_log!r}, "a").write(json.dumps(sys.argv[1:]) + "\\n")
if os.path.exists({namer_fail!r}):
    sys.exit("model: overloaded")
if os.path.exists({namer_race!r}):  # another run names o/r#42 while this one waits on the model
    n = json.load(open({state!r} + "/names.json"))
    n["o/r#42"] = {{"name": "先取的名字"}}
    json.dump(n, open({state!r} + "/names.json", "w"), ensure_ascii=False)
tasks = json.loads(text[text.index("["):])
print("Here: " + json.dumps({{t["key"]: ("工單：" + t["title"])[:12] if t["key"] != "o/r#40" else "太長" * 20
                             for t in tasks}}, ensure_ascii=False))
""")
os.chmod(namer, 0o755)


def names():
    return {e["key"]: e.get("name") for e in board()["tasks"] + board()["done"]}


def calls():
    try:
        return len(open(namer_log).read().splitlines())
    except OSError:
        return 0


given = [k for k, v in json.load(open(state + "/names.json")).items() if k.startswith("zyx1121/x#")]
check("task_new keeps the name it was given", len(given) == 1 and names().get(given[0]) == "後續：補上說明", names())
open(namer_fail, "w").close()
kt("name", KILO_TASKS_NAMER=namer)
os.remove(namer_fail)
check("a failed model leaves the titles", calls() == 1 and not any(v for k, v in names().items() if k not in given),
      names())
kt("name", KILO_TASKS_NAMER=namer)
check("and is not asked again within the hour", calls() == 1, calls())
os.remove(state + "/names.json")
kt("name", KILO_TASKS_NAMER=namer)
check("names go on the board, open and done tasks", names().get("o/r#41") == "工單：a task wa"
      and names().get("o/r#42") == "工單：iOS: a ta", names())
check("a name too long is not shown", names().get("o/r#40") is None, names())
check("the model runs with no tools and no session kept",
      "--no-session-persistence" in open(namer_log).read() and '"--tools", ""' in open(namer_log).read())
kt("name", KILO_TASKS_NAMER=namer)
kt("tick", KILO_TASKS_MAX=0, KILO_TASKS_NAMER=namer)
check("a named task is never asked again, and a tick keeps its name", calls() == 2 and names().get("o/r#41"), calls())
kept = json.load(open(state + "/names.json"))
kept.pop("o/r#42")
json.dump(kept, open(state + "/names.json", "w"), ensure_ascii=False)
open(namer_race, "w").close()
kt("name", KILO_TASKS_NAMER=namer)
os.remove(namer_race)
check("two runs at once: the last does not rename what the other named", names().get("o/r#42") == "先取的名字", names())

# The limits: run outside the service, list reads them from its unit's drop-in.
units = work + "/units"
os.makedirs(units + "/kilo-tasks.service.d")
open(units + "/kilo-tasks.service.d/limits.conf", "w").write("[Service]\nEnvironment=KILO_TASKS_MAX=6\n"
                                                            "Environment=\"KILO_TASKS_PER_HOUR=8\"\n")
e = {"HOME": work, "KILO_SOCKET": sock, "GH_BIN": fake_gh, "KILO_TASKS_STATE": state, "KILO_PROJECTS": projects,
     "KILO_TASKS_OWNERS": "o", "KILO_TASKS_UNIT": units, "PATH": "/usr/bin:/bin"}
put()
out = subprocess.run([sys.executable, "-I", here + "/kilo-tasks", "list"], capture_output=True, text=True, env=e).stdout
check("list shows the limits of the service's drop-in", re.search(r"running \d+/6 .*/8  memory", out.splitlines()[0]), out[:120])

# Engines: nothing above named one, so every tab was asked for exactly as before there was another.
check("with no engine named kilod is asked for a tab as ever", creates and all(c == {"create": True} for c in creates),
      creates)
state = work + "/engines"
tabs.clear(); creates.clear(); told.clear()
codex = {"KILO_TASKS_STATE": state, "KILO_TASKS_PER_HOUR": 99, "KILO_TASKS_MAX": 3}
issues[:] = []
issue(61, "for codex", labels=("loki", "engine:codex"))
issue(62, "also for codex", labels=("loki", "engine:codex"))
issue(63, "for claude")
kt("on", **codex)
old_kilod.append(1)
code, out = kt("tick", **codex)
check("a kilod that knows no engines gets its Claude Code tab closed again, and no task for Codex runs in it",
      "o/r#61" not in owners() and "knows no codex tabs" in out and all(t in [o["tab"] for o in owners().values()]
                                                                       for t in tabs), out)
old_kilod.clear()
for n in (61, 62):
    kt("retry", f"o/r#{n}", **codex)
creates.clear()
code, out = kt("tick", **codex)
check("a task labelled engine:codex gets a Codex tab", {"create": True, "engine": "codex"} in creates
      and owners().get("o/r#61", {}).get("engine") == "codex", (creates, owners()))
check("one Codex tab at a time, and a Claude task behind it is not held back",
      "o/r#62" not in owners() and "o/r#63" in owners() and "engine" not in owners()["o/r#63"], owners())
spent, claude = owners()["o/r#61"]["tab"], owners()["o/r#63"]["tab"]
until = (time.time() + 3600) * 1000
tabs[claude].update(status="Limited", limited=until)
tabs[spent].update(status="Limited", limited=until)
code, out = kt("tick", **codex)
kept = json.load(open(state + "/state.json"))
check("Codex out of quota: its tab is closed and its task is back in the queue, with no failure counted",
      spent not in tabs and "o/r#61" not in owners() and not kept["fails"].get("o/r#61")
      and line_of(kt("list", **codex)[1], 61) == "queued" and "out of quota until" in kt("list", **codex)[1], out)
check("home hears it from kilod alone", told == [], told)
check("a Claude Code tab at its limit keeps its task, as before", owners()["o/r#63"]["tab"] == claude and claude in tabs)
creates.clear()
kt("tick", **codex)
check("no Codex tab opens before the quota is back", creates == [], creates)
kept = json.load(open(state + "/state.json")); kept["codex_until"] = time.time() - 1
json.dump(kept, open(state + "/state.json", "w"))
kt("off", **codex)
kt("tick", **codex)
check("off stops Codex tabs too", creates == [], creates)
kt("on", **codex)
kt("tick", **codex)
check("with the quota back the task is dispatched again", "o/r#61" in owners(), owners())
kt("tick", **codex, KILO_TASKS_CODEX_MAX=2)
check("a higher limit takes the second", "o/r#62" in owners(), owners())

# A task only split into others closes with the list of them: each open, labelled loki, naming it; never as done.
issue(80, "Give Kilo the rest of the iPhone")
issue(81, "voice on the iPhone", body="Item 1 of 2, split from #80.")
issue(82, "camera on the iPhone", body="Split from https://github.com/o/r/issues/80")
issue(83, "unrelated", body="About #800 and x/y#80.")
issue(84, "no label", labels=(), body="Split from #80.")
issue(85, "closed part", body="Split from #80.", state="CLOSED")
tabs["w3"] = {"status": "Working", "since": time.time() * 1000}
kt("claim", "o/r#80", "w3")
_, said = mcp("w3", *[("task_done", {"split": s}) for s in
                      ("#81, #99", "#81, #83", "#81, #84", "#81, #85", "#81, #80", "#81 to #82", "the rest")],
              ("task_done", {"split": "#81, #82", "ran": "split it on kilo", "saw": "2 new issues"}),
              ("task_done", {"ran": "split it into 2 issues on kilo", "saw": "both are in the task list"}))
for (error, words), (what, why) in zip(said, (
        ("a missing issue", "#99 does not exist"), ("an unrelated issue", "#83 does not name"),
        ("an issue without loki", "#84 has no label"), ("a closed issue", "#85 is closed"),
        ("the split issue itself", "is the issue being split"), ("a range", "no ranges"), ("no issue", "no words"),
        ("evidence beside it", "split alone"), ("no split, as iOS work without a device", "real device"))):
    check(f"a split with {what} is refused" if "no split" not in what else "iOS work with no split still needs a device",
          error and why in words, words)
check("and the issue stays open, with no comment", find(80)["state"] == "OPEN" and not find(80).get("comments"), find(80))
_, said = mcp("w3", ("task_done", {"split": "#81, https://github.com/o/r/issues/82"}), GH_BIN=work + "/no-gh")
check("with GitHub away a split changes nothing", said[0][0] and "unknown" in said[0][1], said)
_, said = mcp("w3", ("task_done", {"split": "#81, https://github.com/o/r/issues/82"}))
check("a split closes as not planned, its comment says split and names the new issues, and home is told",
      not said[0][0] and find(80)["state"] == "CLOSED" and find(80)["stateReason"] == "NOT_PLANNED"
      and "Split, not done" in find(80)["comments"][-1] and "o/r#81" in find(80)["comments"][-1]
      and "o/r#82" in find(80)["comments"][-1] and "Done.**" not in find(80)["comments"][-1]
      and any("o/r/issues/80" in r and "o/r#82" in r for r in reports), (said, find(80)))
kt("tick")
check("and the next tick leaves it closed", find(80)["state"] == "CLOSED", find(80))

# Scratch folders: one per Claude Code task, named in its brief, swept once the task has been closed for a day.
def git(*args):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], capture_output=True, text=True)


def ago(seconds):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - seconds))


for i in issues:
    i["state"] = "CLOSED"
json.dump({}, open(state + "/state.json", "w"))
folders = work + "/.cache/kilo-scratch/tasks/o/r"
issue(90, "a task with a worktree")
kt("tick")
own = owners().get("o/r#90", {}).get("tab")
check("a task's scratch folder is made and its brief names it", os.path.isdir(folders + "/90")
      and folders + "/90" in briefs.get(own, [""])[0] and "不要刪它" in briefs[own][0], briefs.get(own))
check("a Codex task gets none: its sandbox cannot write there", not os.path.exists(folders + "/61"))
check("a task that is no alert gets no alert rule", "只查不改" not in briefs[own][0])
issue(91, "golem: portal.winlab.tw: Keycloak /users 401")
kt("tick", KILO_TASKS_MAX=2, KILO_TASKS_PER_HOUR=99)
alert = owners().get("o/r#91", {}).get("tab")
check("an alert task's brief carries the shared-infrastructure rule (golem#101)",
      "只查不改" in briefs.get(alert, [""])[0] and "最壞情況與還原法" in briefs[alert][0], briefs.get(alert))
issues.remove(find(91))
json.dump(issues, open(issues_file, "w"))
tabs.pop(alert, None)

main = work + "/main"
git("init", "-q", main)
git("-C", main, "commit", "-q", "--allow-empty", "-m", "first")
made = git("-C", main, "worktree", "add", "-q", "-b", "topic", folders + "/90/wt")
open(folders + "/90/wt/left", "w").close()
os.makedirs(folders + "/90/mod")
open(folders + "/90/mod/file", "w").close()
os.chmod(folders + "/90/mod", 0o555)
outside = work + "/outside"
os.makedirs(outside)
open(outside + "/keep", "w").close()
os.symlink(outside, folders + "/90/link")
other = work + "/.cache/kilo-scratch/other.abcd"
os.makedirs(other)
kt("sweep")
check("an open task's folder stays", os.path.isdir(folders + "/90/wt"), made)
close(90)
find(90)["closedAt"] = ago(2 * 86400)
kt("sweep")
check("and while a tab is bound to it", os.path.isdir(folders + "/90/wt"))
tabs.pop(own)
kt("tick")
find(90)["closedAt"] = ago(3600)
kt("sweep")
check("a task closed for an hour keeps it", "o/r#90" not in owners() and os.path.isdir(folders + "/90/wt"), owners())
find(90)["closedAt"] = ago(2 * 86400)
open(gh_fail, "w").close()
kt("sweep")
os.remove(gh_fail)
check("with GitHub away nothing is swept", os.path.isdir(folders + "/90/wt"))
worker = subprocess.Popen(["sleep", "60"], cwd=folders + "/90/wt")
kt("sweep")
worker.kill()
worker.wait()
check("a folder a process works in stays", os.path.isdir(folders + "/90/wt"))
code, out = kt("sweep")
check("closed for a day: the folder is gone, read-only parts too", not os.path.exists(folders + "/90"), out)
check("and its repository has forgotten the worktree and kept the branch",
      git("-C", main, "worktree", "list").stdout.count("\n") == 1
      and "topic" in git("-C", main, "branch").stdout, git("-C", main, "worktree", "list").stdout)
check("what a link in it named, and other folders beside the tasks', stay",
      os.path.exists(outside + "/keep") and os.path.isdir(other))

# What no task owns (zyx1121/backlog#127): finished worktrees under ~/src, and loose entries in the scratch folder.
hub, clone = work + "/hub.git", work + "/src/o/r"
git("init", "-q", "--bare", "-b", "main", hub)
git("clone", "-q", hub, clone)
open(clone + "/.gitignore", "w").write("node_modules\n.env.local\n")
git("-C", clone, "add", ".gitignore")
git("-C", clone, "commit", "-q", "-m", "first")
git("-C", clone, "push", "-q", "origin", "HEAD:main")
git("-C", clone, "remote", "set-head", "origin", "main")
git("-C", clone, "config", "remote.origin.url", "https://github.com/o/r.git")
pulls = []


def tree(name, pull=None, closed=2 * 86400, pushed=False, ahead=True):
    path = f"{work}/src/o/r-{name}"
    git("-C", clone, "worktree", "add", "-q", "-b", name, path, "origin/main")
    if ahead:
        git("-C", path, "commit", "-q", "--allow-empty", "-m", name)
    head = git("-C", path, "rev-parse", "HEAD").stdout.strip()
    if pushed:
        git("-C", clone, "update-ref", f"refs/remotes/origin/{name}", head)
    if pull:
        pulls.append({"number": len(pulls) + 1, "state": pull, "headRefName": name, "headRefOid": head,
                      "closedAt": None if pull == "OPEN" else ago(closed)})
    return path


merged, fresh, opened = tree("merged", "MERGED"), tree("fresh", "MERGED", closed=3600), tree("opened", "OPEN", pushed=True)
dropped, lost = tree("dropped", "CLOSED", pushed=True), tree("lost", "CLOSED")
none, later = tree("none", pushed=True), tree("later", "MERGED")
git("-C", later, "commit", "-q", "--allow-empty", "-m", "after the merge")
dirty, untracked, secret = tree("dirty", "MERGED"), tree("untracked", "MERGED"), tree("secret", "MERGED")
open(dirty + "/.gitignore", "a").write("x\n")
open(untracked + "/new", "w").close()
open(secret + "/.env.local", "w").close()
os.makedirs(merged + "/node_modules/x")
open(merged + "/node_modules/x/y", "w").close()
held, noted, idle = tree("held", "MERGED"), tree("noted", "MERGED"), tree("idle", ahead=False)
git("-C", clone, "worktree", "lock", "--reason", "until the film ships", held)
os.makedirs(work + "/.claude/projects/p/memory")
open(work + "/.claude/projects/p/memory/n.md", "w").write("run ~/src/o/r-noted/x.py and kilo-scratch/noted/y\n")
busy = tree("busy", "MERGED")
json.dump(pulls, open(pulls_file, "w"))
loose = work + "/.cache/kilo-scratch"
for name in ("noted", "old", "copy", "undo"):
    os.makedirs(f"{loose}/{name}/in")
open(loose + "/old.txt", "w").close()
open(loose + "/undo/in/state-rollback.sql", "w").close()
os.symlink(outside, loose + "/away")
git("init", "-q", loose + "/copy/in")
git("-C", loose + "/copy/in", "commit", "-q", "--allow-empty", "-m", "only here")
issue(89, "a closed task a promise still needs")
close(89)
find(89)["closedAt"] = ago(2 * 86400)
os.makedirs(folders + "/89/bin")
kt("promise", "add", "2099-01-01 10:00", "run ~/.cache/kilo-scratch/tasks/o/r/89/bin/compare.py")
stay = [fresh, opened, lost, none, later, dirty, untracked, secret, held, noted, busy]
worker = subprocess.Popen(["sleep", "60"], cwd=busy)
code, out = kt("sweep", "-n", KILO_WORKBENCH="")
check("sweep -n removes nothing and says what would go", all(map(os.path.isdir, stay + [merged, dropped]))
      and f"would sweep worktree {merged}" in out and f"stays {held}: locked: until the film ships" in out, out)
code, out = kt("sweep", KILO_WORKBENCH="")
check("a worktree whose pull request merged or closed goes, its branch stays", not os.path.exists(merged)
      and not os.path.exists(dropped) and "merged" in git("-C", clone, "branch").stdout, out)
check("one that is new, open, unpushed, changed, locked, named, in use or holds an ignored file stays",
      all(map(os.path.isdir, stay)), ([p for p in stay if not os.path.isdir(p)], out))
check("one on the default branch stays while it was used lately", os.path.isdir(idle), out)
check("loose scratch that changed lately stays", os.path.isdir(loose + "/old") and os.path.exists(loose + "/old.txt"), out)
check("a closed task's folder an open promise names stays", os.path.isdir(folders + "/89/bin")
      and "a promise names it" in out, out)
broken = open(state + "/promises.json").read()
open(state + "/promises.json", "w").write("{")
code, out = kt("sweep", KILO_WORKBENCH="", KILO_TASKS_QUIET=0)
check("promises that cannot be read: nothing is swept", os.path.isdir(folders + "/89/bin")
      and os.path.isdir(loose + "/old"), out)
open(state + "/promises.json", "w").write(broken)
code, out = kt("sweep", KILO_WORKBENCH="", KILO_TASKS_QUIET=0)
worker.kill()
worker.wait()
check("quiet long enough: the loose folder, the loose file and the default branch's worktree go",
      not any(map(os.path.exists, (loose + "/old", loose + "/old.txt", idle))), out)
check("a loose folder a note names, one with unpushed commits, one with a rollback file, and a link stay",
      os.path.isdir(loose + "/noted") and os.path.isdir(loose + "/undo/in")
      and os.path.isdir(loose + "/copy/in") and os.path.islink(loose + "/away") and os.path.exists(outside + "/keep"), out)
check("and still no worktree that must stay went", all(map(os.path.isdir, stay)), out)

# The MacBook's task folders (issue #377): made by kilo-workbench, swept with the task.
def wb(command, key):
    r = subprocess.run([fake_ssh, "wb", "kilo-workbench", command], input=key, capture_output=True, text=True)
    return r.returncode, r.stdout.strip() + r.stderr.strip()


check("the brief names the MacBook's folder and the simulator name",
      "kilo-workbench path" in briefs[own][0] and "kt o/r#90" in briefs[own][0], briefs[own][0])
code, made_path = wb("path", "o/r#92")
check("path makes the task's folder under the root", code == 0 and made_path == os.path.realpath(wb_root) + "/o/r/92"
      and os.path.isdir(made_path), made_path)
for bad in ("o/r#92; rm -rf /", "../x#1", "o/..#1", "o/r#", "o/r#1\no/r#2"):
    code, out = wb("path", bad)
    check(f"path refuses the key {bad!r}", code != 0 and "task key" in out, out)
os.makedirs(wb_root + "/o", exist_ok=True)
os.symlink(outside, wb_root + "/o/away")
code, out = wb("clean", "o/away#1")
check("clean refuses a link out of the root, and what it names stays", code != 0 and os.path.exists(outside + "/keep"), out)
os.remove(wb_root + "/o/away")
wbmain = work + "/wbmain"
git("init", "-q", wbmain)
git("-C", wbmain, "commit", "-q", "--allow-empty", "-m", "first")
for n in (93, 94, 95):
    issue(n, f"workbench task {n}")
    code, path = wb("path", f"o/r#{n}")
    git("-C", wbmain, "worktree", "add", "-q", "--detach", path + "/wt")
    open(path + "/wt/DerivedData", "w").write("x" * 4096)
json.dump({"devices": {"iOS-27-3": [
    {"name": "kt o/r#93", "udid": "U93", "state": "Booted"},
    {"name": "kt o/r#94 iPad", "udid": "U94", "state": "Shutdown"},
    {"name": "iPhone 18 Pro", "udid": "MINE", "state": "Shutdown"}]}}, open(wb_sims, "w"))
close(93)
find(93)["closedAt"] = ago(2 * 86400)
close(94)
find(94)["closedAt"] = ago(3600)
open(wb_away, "w").close()
code, out = kt("sweep")
os.remove(wb_away)
check("a MacBook away: nothing swept, and said so", os.path.isdir(wb_root + "/o/r/93/wt") and "workbench not swept" in out, out)
code, out = kt("sweep")
sims_now = [d["udid"] for d in json.load(open(wb_sims))["devices"]["iOS-27-3"]]
check("closed for a day: its MacBook folder and simulator go, the booted one shut down first",
      not os.path.exists(wb_root + "/o/r/93") and "U93" not in sims_now and "simctl shutdown U93" in open(wb_calls).read(), out)
check("and the repository there forgot the worktree", "/93/" not in git("-C", wbmain, "worktree", "list").stdout,
      git("-C", wbmain, "worktree", "list").stdout)
check("closed for an hour, and an open task, keep theirs; a simulator not named for a task stays",
      os.path.isdir(wb_root + "/o/r/94/wt") and os.path.isdir(wb_root + "/o/r/95/wt") and "U94" in sims_now
      and "MINE" in sims_now, (out, sims_now))
code, out = kt("sweep", KILO_WORKBENCH_CAP=1)
sims_now = [d["udid"] for d in json.load(open(wb_sims))["devices"]["iOS-27-3"]]
check("over the cap a task closed for an hour goes too, an open one never",
      not os.path.exists(wb_root + "/o/r/94") and "U94" not in sims_now and os.path.isdir(wb_root + "/o/r/95/wt")
      and "over the cap" in out, out)
code, out = kt("sweep", KILO_WORKBENCH="")
check("with no MacBook named the sweep does not reach for one", "workbench" not in out, out)

# A repository renamed (issue #414): its old name and its new one are one task, never 2 tabs.
json.dump({"old/r": "o/r"}, open(renames_file, "w"))
st = json.load(open(state + "/state.json"))
st["owners"] = {}  # what earlier checks left bound (an issue they removed) is no part of this one
json.dump(st, open(state + "/state.json", "w"))
issue(96, "filed under an old name")
find(96)["indexed"] = False
kt("on")
code, out = kt("tick", "old/r#96", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=99)
find(96)["indexed"] = True
code2, out2 = kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=99)
keys96 = [k for k in owners() if k.endswith("#96")]
check("a task named by its repository's old name is kept under the new one, with one tab",
      keys96 == ["o/r#96"] and "opened tab" in out and "opened tab" not in out2, (keys96, out, out2))
issue(97, "kept under an old name before the fix")
tabs["r97"] = {"status": "Working", "since": time.time() * 1000}
st97 = json.load(open(state + "/state.json"))
st97["owners"]["old/r#97"] = {"tab": "r97", "since": time.time(), "misses": 0}
json.dump(st97, open(state + "/state.json", "w"))
before = len(tabs)
code, out = kt("tick", KILO_TASKS_PER_HOUR=99, KILO_TASKS_MAX=99)
keys97 = {k: o["tab"] for k, o in owners().items() if k.endswith("#97")}
check("a task kept under an old name moves to the new one with its tab, and no second tab opens",
      keys97 == {"o/r#97": "r97"} and len(tabs) == before and "renamed old/r#97: now o/r#97" in out, (keys97, out))
issue(98, "claimed by an old name")
tabs["r98"] = {"status": "Working", "since": time.time() * 1000}
code, out = kt("claim", "old/r#98", "r98")
check("claim by an old name binds the task under the new one", "o/r#98" in owners() and "old/r#98" not in owners()
      and "claim o/r#98" in out, out)
for n in (96, 97, 98):
    close(n)
kt("tick", KILO_TASKS_MAX=0)
code, out = kt("new", "old/r", "test: filed by an old name", KILO_TASKS_MAX=0)
check("new prints the issue under the repository's name now", code == 0 and "github.com/o/r/issues/" in out, out)
os.remove(renames_file)

print(f"{'FAILED' if failed else 'passed'}: {failed} failed")
sys.exit(1 if failed else 0)
