#!/usr/bin/env python3
"""Checks scripts/kilo-golem against a fake golem, a fake kilod socket and a fake gh, by absolute paths in a new
directory: python3 -I scripts/kilo-golem-check.py (CI job `triggers`)."""
import hashlib, hmac, http.server, json, os, socket, subprocess, sys, tempfile, threading, time, urllib.parse
import urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
work = tempfile.mkdtemp(prefix="kilo-golem-")
SOCK, STATE, LEDGER, GHLOG = work + "/kilo.sock", work + "/state", work + "/ledger.jsonl", work + "/gh.log"
SECRET = "s" * 32

# ---- fake kilod ----
heard, reply = [], {"ok": True}
server = socket.socket(socket.AF_UNIX)
server.bind(SOCK)
server.listen(8)


def serve():
    while True:
        c, _ = server.accept()
        ask = json.loads(c.makefile().readline())
        if "notify_home" in ask:
            if reply["ok"]:
                heard.append(ask)
            c.sendall((json.dumps(reply) + "\n").encode())
        elif "watch" in ask:
            c.sendall(b'{"type":"kilo_tabs","tabs":[]}\n')
        else:
            c.sendall(b'[{"id":"home-0"}]\n')
        c.close()


threading.Thread(target=serve, daemon=True).start()

# ---- fake golem ----
feed = {"events": [], "notices": [], "open": [], "services": []}


class Golem(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("authorization") != "Bearer tok":
            return self.send(401, {})
        url = urllib.parse.urlparse(self.path)
        q = dict(urllib.parse.parse_qsl(url.query))
        if url.path == "/events":
            last = feed["events"][-1]["id"] if feed["events"] else 0
            if "after" not in q:
                return self.send(200, {"cursor": last, "events": [], "open": feed["open"]})
            rows = [e for e in feed["events"] if e["id"] > int(q["after"])][:int(q.get("limit", 100))]
            return self.send(200, {"cursor": rows[-1]["id"] if rows else max(int(q["after"]), last), "events": rows,
                                   "open": feed["open"]})
        if url.path == "/notices":
            last = feed["notices"][-1]["id"] if feed["notices"] else 0
            after = int(q.get("after", 0))
            rows = [n for n in feed["notices"] if n["id"] > after and "since" not in q]
            return self.send(200, {"cursor": rows[-1]["id"] if rows else max(after, last), "notices": rows})
        self.send(404, {})

    def do_POST(self):
        self.rfile.read(int(self.headers.get("content-length") or 0))
        text = json.dumps(feed["services"])
        self.send(200, {"jsonrpc": "2.0", "id": 1, "result": {"content": [{"type": "text", "text": text}]}})

    def send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


golem = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Golem)
threading.Thread(target=golem.serve_forever, daemon=True).start()

# ---- fake gh: every call logged; an issue create answers a URL ----
gh = work + "/gh"
open(gh, "w").write(f"""#!/bin/sh
echo "$*" >> {GHLOG}
case "$*" in
  "issue create"*) n=$(grep -c '^issue create' {GHLOG}); echo "https://github.com/zyx-tw/golem/issues/$((100+n))";;
  "issue view"*"--json state"*) echo '{{"state":"OPEN"}}';;
  *) echo '[]';;
esac
""")
os.chmod(gh, 0o755)
open(GHLOG, "w").close()

ENV = {"PATH": os.environ["PATH"], "HOME": work, "KILO_SOCKET": SOCK, "GOLEM_URL": f"http://127.0.0.1:{golem.server_address[1]}",
       "KILO_GOLEM_STATE": STATE, "KILO_GOLEM_LEDGER": LEDGER, "KILO_GOLEM_TOKEN": "tok", "KILO_GOLEM_SECRET": SECRET,
       "KILO_TASKS_BIN": HERE + "/kilo-tasks", "GH_BIN": gh, "KILO_TASKS_STATE": work + "/tasks",
       "KILO_PROJECTS": work + "/projects", "KILO_GOLEM_NO_REPAIR": "600", "KILO_GOLEM_REPAIR": "3600",
       "KILO_GOLEM_LISTEN": "127.0.0.1:0", "KILO_GOLEM_HOLD": "0", "KILO_GOLEM_FALLBACK": "600", "TZ": "Asia/Taipei"}


def sync(**env):
    r = subprocess.run([sys.executable, "-I", HERE + "/kilo-golem", "sync"], capture_output=True, text=True,
                       env=dict(ENV, **env), timeout=60)
    if r.returncode:
        print(r.stdout, r.stderr)
    return r


now_ms = lambda: int(time.time() * 1000)
seq = [0]


def incident(iid, project="test-golem", title="HTTP 404 from https://example.test/", opened=None, resolved=None):
    return {"id": iid, "rule": "probe", "project": project, "severity": "error", "title": title,
            "openedAt": opened or now_ms(), "lastAt": now_ms(), "resolvedAt": resolved, "hits": 1, "explanation": None}


def event(kind, inc):
    seq[0] += 1
    feed["events"].append({"id": seq[0], "type": kind, "ts": now_ms(), "incident": inc})


def gh_calls(prefix):
    return [l for l in open(GHLOG).read().splitlines() if l.startswith(prefix)]


failed = 0


def check(name, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + name)
    failed += not ok


# 1. The first round only learns where the feed is.
old = incident("old", project="carrel.winlab.tw", opened=now_ms() - 86400_000)
feed["open"] = [old]
event("opened", old)
sync()
check("first round tells nothing", heard == [])
check("first round files no task", gh_calls("issue create") == [])
st = json.load(open(STATE + "/state.json"))
check("first round sets the cursor", st["events"] == 1 and "old" in st["incidents"])

# 2. An opening is told once, with its project and title.
a = incident("a")
event("opened", a)
sync()
check("an opening is told", len(heard) == 1 and "test-golem" in heard[0]["notify_home"] and "404" in heard[0]["notify_home"])
check("it says golem only tells", "只會通知" in heard[0]["notify_home"])
sync()
check("no repeat on the next round", len(heard) == 1)
check("ledger has the opening", any(json.loads(l)["kind"] == "incident.opened" for l in open(LEDGER)))

# 3. kilod away: the message stays owed and goes once it is back.
b = incident("b", project="ui.zyx.tw", title="container ui down")
feed["services"] = [{"name": "ui", "project": "ui.zyx.tw", "repo": "zyx-tw/ui", "mode": "ask"}]
event("opened", b)
reply["ok"] = False
sync()
check("kilod refuses: nothing counted", len(heard) == 1)
reply["ok"] = True
sync()
check("kilod back: told once", len(heard) == 2 and "ui.zyx.tw" in heard[1]["notify_home"])
check("a registered service says golem repairs", "會先試著修" in heard[1]["notify_home"])
sync()
check("still told once", len(heard) == 2)

# 4. Still open past the limit: one task; resolved: closed with the mark.
st = json.load(open(STATE + "/state.json"))
st["incidents"]["a"]["openedAt"] -= 700_000  # 11+ minutes: past the no-repair limit
st["incidents"]["b"]["openedAt"] -= 700_000  # but under the repair limit
json.dump(st, open(STATE + "/state.json", "w"))
sync()
made = gh_calls("issue create")
check("one task for the unrepairable incident", len(made) == 1 and "test: golem: test-golem" in made[0])
check("none yet for the one golem repairs", not any("ui.zyx.tw" in m for m in made))
sync()
check("no second task", len(gh_calls("issue create")) == 1)
a_res = dict(a, resolvedAt=now_ms())
event("resolved", a_res)
sync()
check("resolved is told when the opening was", len(heard) == 3 and "已恢復" in heard[2]["notify_home"])
closes = gh_calls("issue close")
comments = [l for l in gh_calls("issue comment")]
check("the task is closed", len(closes) == 1 and "101" in closes[0])
check("with the kilo:done mark", "<!-- kilo:done -->" in open(GHLOG).read() and len(comments) == 1)

# 5. An incident open at the first round resolves quietly.
event("resolved", dict(old, resolvedAt=now_ms()))
sync()
check("a first-round incident resolves quietly", len(heard) == 3)

# 6. The same incident opening again within the quiet hour is not told again.
a2 = incident("a", opened=now_ms() + 1)
event("opened", a2)
sync()
check("a reopening within the hour is quiet", len(heard) == 3)

# 7. A flood: 5 openings in one round become 1 summary.
for i in range(5):
    event("opened", incident(f"f{i}", project=f"svc{i}", title=f"down {i}"))
sync()
check("a flood is one summary", len(heard) == 4 and "5 個告警" in heard[3]["notify_home"])

# 7b. One cause, 2 openings of one project in 2 rounds 16 s apart (enderchest's backups, 12-13): 1 message.
time.sleep(0.1)
event("opened", incident("b163", project="enderchest", title="backup vm/163 is 47 hours old"))
sync(KILO_GOLEM_HOLD="30")
check("an opening waits for others of its project", len(heard) == 4)
event("opened", incident("b164", project="enderchest", title="backup vm/164 is 71 hours old"))
sync(KILO_GOLEM_HOLD="30")
check("still waiting", len(heard) == 4)
st = json.load(open(STATE + "/state.json"))
for o in st["owed"]:
    o["at"] -= 31
json.dump(st, open(STATE + "/state.json", "w"))
sync(KILO_GOLEM_HOLD="30")
check("one project's openings go as 1 message", len(heard) == 5 and "enderchest：2 個一起打開" in heard[4]["notify_home"]
      and "vm/163" in heard[4]["notify_home"] and "vm/164" in heard[4]["notify_home"])
sync(KILO_GOLEM_HOLD="30")
check("and only once", len(heard) == 5)

# 8. Deploy notices reach the ledger; ci notices do not.
feed["notices"] += [{"id": 1, "ts": now_ms(), "kind": "deploy.live", "repo": "zyx-tw/golem", "sha": "abc",
                     "version": "sha-abc1234", "target": "golem", "url": None},
                    {"id": 2, "ts": now_ms(), "kind": "ci.passed", "repo": "zyx-tw/golem", "sha": "abc"}]
sync()
kinds = [json.loads(l)["kind"] for l in open(LEDGER)]
check("deploy.live in the ledger", "deploy.live" in kinds and "ci.passed" not in kinds)
check("no message for a deploy", len(heard) == 5)

# 9. The webhook: a signed request wakes a round at once; a bad one is refused.
d = subprocess.Popen([sys.executable, "-I", HERE + "/kilo-golem", "run"], stdout=subprocess.PIPE, text=True,
                     env=ENV)
port = int(d.stdout.readline().split(":")[-1])
time.sleep(1.5)  # its first round
c = incident("c", project="hook-test", title="woken by the webhook")
event("opened", c)
body = json.dumps({"id": seq[0], "type": "opened"}).encode()


def post(sig_secret, ts=None):
    ts = str(ts or int(time.time()))
    sig = "v1=" + hmac.new(sig_secret.encode(), ts.encode() + b"." + body, hashlib.sha256).hexdigest()
    req = urllib.request.Request(f"http://127.0.0.1:{port}/golem", data=body, method="POST",
                                 headers={"x-golem-timestamp": ts, "x-golem-signature": sig})
    try:
        return urllib.request.urlopen(req, timeout=5).status
    except urllib.error.HTTPError as e:
        return e.code


check("a bad signature is refused", post("wrong" * 8) == 401)
check("an old timestamp is refused", post(SECRET, int(time.time()) - 3600) == 401)
check("a good one is taken", post(SECRET) == 204)
for _ in range(50):
    if len(heard) == 6:
        break
    time.sleep(0.1)
check("the webhook woke a round", len(heard) == 6 and "hook-test" in heard[5]["notify_home"])
d.terminate()
d.wait()

# 10. A restart neither loses nor repeats.
e = incident("e", project="restart-test")
event("opened", e)
sync()
sync()
check("after a restart: told once", len([h for h in heard if "restart-test" in h["notify_home"]]) == 1)

r = subprocess.run([sys.executable, "-I", HERE + "/kilo-golem", "open", "--json"], capture_output=True, text=True, env=ENV)
check("open lists what is open", "restart-test" in r.stdout and "carrel.winlab.tw" not in r.stdout)

sys.exit(1 if failed else 0)
