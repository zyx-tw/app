#!/bin/bash
# Checks kilod without touching the one kilo.service runs: a kilod of its own, on its own socket and state, with a
# stand-in Claude Code that starts two children, one in its process group (as Claude Code starts its MCP servers)
# and one that leaves it (as the Bash tool's shells do). Run on kilo after a build:
# scripts/kilod-check.sh [path to kilod]. kilod runs as a user service with its cgroup delegated, as kilo.service
# runs it. The check opens tabs, follows one, sends it words, closes it, and checks that the watcher heard each
# change and that no process is left behind.
set -euo pipefail
# A user service needs the user manager: kilod itself runs under the system one, with no session of its own.
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
kilod=$(realpath "${1:-.build/release/kilod}")
work=$(mktemp -d)
unit=kilo-check-$$.service
cleanup() {
  systemctl --user stop "$unit" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work/run"
cat > "$work/claude" <<'FAKE'
#!/bin/bash
sleep 99999 &
setsid sleep 99998 &
while IFS= read -r line; do
  # Claude Code says it took a message by sending it back with its id; one still in its queue is not.
  case "$line" in
    *'"type":"user"'*'"uuid"'*|*'"uuid"'*'"type":"user"'*)
      uuid=$(sed -E 's/.*"uuid":"([^"]+)".*/\1/' <<<"$line")
      case "$line" in
        *'keep me queued'*) echo "$line" >> "$(dirname "$0")/queued"; continue;;
        *) echo "{\"type\":\"user\",\"isReplay\":true,\"uuid\":\"$uuid\",\"message\":{\"role\":\"user\",\"content\":\"\"}}";;
      esac;;
  esac
  case "$line" in
    *'"set_model"'*) id=$(sed -E 's/.*"request_id":"([^"]+)".*/\1/' <<<"$line")
      model=$(sed -E 's/.*"model":"([^"]+)".*/\1/' <<<"$line")
      echo "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":{\"model\":\"$model\"}}}"
      continue;;
    *'"apply_flag_settings"'*) id=$(sed -E 's/.*"request_id":"([^"]+)".*/\1/' <<<"$line")
      echo "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":{}}}"
      continue;;
    # Fable needs credits this account ran out of: Claude Code writes its own words in place of an answer.
    *'need credits'*)
      if [ "${model:-}" = opus ]; then echo "answered-by-opus" >> "$(dirname "$0")/credits"
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}'
      else echo "refused-${model:-none}" >> "$(dirname "$0")/credits"
        echo '{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"model":"<synthetic>","content":[{"type":"text","text":"Fable 5.2 requires usage credits. Switch to another model to continue."}]}}'
      fi
      echo '{"type":"result","subtype":"success"}'; continue;;
  esac
  case "$line" in
    *'"initialize"'*) id=$(sed -E 's/.*"request_id":"([^"]+)".*/\1/' <<<"$line")
      echo "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":{}}}";;
    *'/clear'*) echo "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"$(cat /proc/sys/kernel/random/uuid)\"}"
      echo '{"type":"result","subtype":"success"}';;
    *'"control_response"'*) echo "$line" >> "$(dirname "$0")/answers"
      case "$line" in *'"q1"'*) echo '{"type":"result","subtype":"success"}';; esac;;
    *'kilod 剛重啟'*) echo "$line" >> "$(dirname "$0")/resumed"
      echo '{"type":"result","subtype":"success"}';;
    *'kilo-internal'*) echo "$line" >> "$(dirname "$0")/internal"
      echo '{"type":"result","subtype":"success"}';;
    *'need permission'*)
      echo '{"type":"control_request","request_id":"p1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"rm -f *"},"decision_reason_type":"subcommandResults","tool_use_id":"t1"}}'
      echo '{"type":"control_request","request_id":"p2","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[]},"requires_user_interaction":true,"tool_use_id":"t2"}}';;
    *'ask me'*)
      echo '{"type":"control_request","request_id":"q1","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which one?","header":"Pick","options":[{"label":"A"},{"label":"B"}],"multiSelect":false}]},"requires_user_interaction":true,"tool_use_id":"t3"}}';;
    *'go background'*) echo '{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"sleep"}]}'
      echo '{"type":"result","subtype":"success"}';;
    *'"type":"user"'*) echo '{"type":"assistant","message":{"content":[{"type":"text","text":"hi"}]}}'; sleep 1
      echo '{"type":"result","subtype":"success","result":"All done: the report is here."}';;
  esac
done
FAKE
chmod +x "$work/claude"
echo "how the home conversation speaks" > "$work/voice.md"
export KILO_SOCKET=$work/run/kilo.sock
if "$kilod" extra 2>/dev/null; then echo "FAIL: kilod took an argument"; exit 1; fi
start() {
  # A socket file left by the kilod before would pass for the new one before it listens.
  rm -f "$KILO_SOCKET"
  systemd-run --user --quiet --collect --unit "$unit" -p Delegate=yes \
    -E KILO_SOCKET="$KILO_SOCKET" -E STATE_DIRECTORY="$work/state" -E ZYX_CLAUDE="$work/claude" -E ZYX_ACCOUNTS= -E ZYX_HOME_VOICE="$work/voice.md" -E KILO_STOP_SETTLE=1.5 \
    "$kilod"
  for _ in $(seq 50); do [ -S "$KILO_SOCKET" ] && break; sleep 0.1; done
}
start
if "$kilod" 2>/dev/null; then echo "FAIL: a second kilod ran"; exit 1; fi
log_allowed() { journalctl --user -u "$unit" --no-pager -q | grep -E "^.*allowed [0-9T:Z-]+ tab=[0-9a-f-]{36} tool=Bash reason=subcommandResults$" >/dev/null; }
journalctl --user -u "$unit" --no-pager -q | grep -q "cgroup: each session runs in a group of its own" \
  || { echo "FAIL: kilod did not take its cgroup"; journalctl --user -u "$unit" --no-pager -q | tail -5; exit 1; }
export KILO_IDS=$work/ids.json
KILO_FAKE=$work/claude python3 -I - <<'PY'
import json, os, socket, sys, threading, time
path, fake = os.environ["KILO_SOCKET"], os.environ["KILO_FAKE"].encode()
def connect(hello):
    s = socket.socket(socket.AF_UNIX); s.connect(path); s.sendall((json.dumps(hello) + "\n").encode()); return s
def once(hello):
    s = connect(hello); line = s.makefile().readline(); s.close(); return json.loads(line)
def left():
    # The stand-ins and their children, wherever they went: matched by their exact command lines.
    count = 0
    for p in filter(str.isdigit, os.listdir("/proc")):
        try: args = open(f"/proc/{p}/cmdline", "rb").read().split(b"\0")
        except OSError: continue
        if args[:2] in ([b"sleep", b"99999"], [b"sleep", b"99998"]) or (len(args) > 1 and args[1] == fake): count += 1
    return count
heard = []
watch = connect({"watch": True})
threading.Thread(target=lambda: [heard.append(json.loads(l)) for l in watch.makefile()], daemon=True).start()
def tabs(): time.sleep(0.4); return heard[-1]["tabs"]
def check(what, ok):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok: sys.exit(1)
check("a watcher hears the tabs at once", tabs() == [])
a, b = once({"create": True})["id"], once({"create": True})["id"]
check("two new tabs, in order", [t["id"] for t in tabs()] == [a, b])
check("moving answers", once({"move": b, "to": 0}) == {"ok": True})
check("the watcher hears the new order", [t["id"] for t in tabs()] == [b, a])
check("a place past the end is the last", once({"move": b, "to": 9}) == {"ok": True} and [t["id"] for t in tabs()] == [a, b])
time.sleep(0.5)
check("each runs with both its children", left() == 6)
follow = connect({"attach": a}); lines = follow.makefile()
check("a client follows a tab", json.loads(lines.readline())["type"] == "zyx_attached")
follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "hi"}}) + "\n").encode())
check("the watcher hears it work", tabs()[0]["status"] == "Working")
time.sleep(1.5)
check("and go idle", tabs()[0]["status"] == "Idle")
follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "go background"}}) + "\n").encode())
time.sleep(0.5)
check("a done turn with work in the background waits on it", tabs()[0]["status"] == "Waiting on 1 task" and tabs()[0]["background"])
late = connect({"attach": a}); late_lines = late.makefile(); late_lines.readline()
check("a client that attaches later hears the background tasks", json.loads(late_lines.readline()).get("subtype") == "background_tasks_changed")
late.close()
# A safety check Claude Code asks about in bypass mode is answered at once; a question for the person waits.
d = once({"create": True})["id"]
asker = connect({"attach": d}); asked = asker.makefile(); asked.readline()
asker.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "need permission"}}) + "\n").encode())
time.sleep(1)
answers = [json.loads(l)["response"] for l in open(os.path.dirname(os.environ["KILO_FAKE"]) + "/answers")] \
    if os.path.exists(os.path.dirname(os.environ["KILO_FAKE"]) + "/answers") else []
check("kilod allows a safety check by itself, with the input as it was",
      [(r["request_id"], r["response"]["behavior"], r["response"]["updatedInput"]) for r in answers] == [("p1", "allow", {"command": "rm -f *"})])
status = next(t["status"] for t in tabs() if t["id"] == d)
check("a question for the person still waits for them", status.startswith("Needs"))
asker.settimeout(0.5); seen = []
try:
    while True: seen.append(json.loads(asked.readline()))
except Exception: pass
check("and only that one reaches the client", [e["request_id"] for e in seen if e.get("type") == "control_request"] == ["p2"])
asker.close(); once({"close": d})
check("closing answers", once({"close": a}) == {"ok": True})
check("the follower is let go", any(json.loads(l).get("reason") == "closed" for l in lines))
check("the watcher hears the tab go", [t["id"] for t in tabs()] == [b])
time.sleep(3.5)
check("nothing of the closed tab runs, not even what left its process group", left() == 3)
check("a closed tab is not followed", once({"attach": a})["reason"] == "missing")
check("an unknown tab does not close", once({"close": a}) == {"ok": False})
follow = connect({"attach": b}); lines = follow.makefile(); lines.readline()
follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "/clear"}}) + "\n").encode())
moved = tabs()[0]["id"]
check("/clear moves the tab to the new conversation, in its place", len(tabs()) == 1 and moved != b)
check("and the old id is no tab any more", once({"attach": b})["reason"] == "missing")
follow.close()
# Work in the background when kilod stops: the restart must tell this tab to go on.
busy = connect({"attach": moved}); busy.makefile().readline()
busy.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "go background"}}) + "\n").encode())
time.sleep(0.5); busy.close()
c = once({"create": True})["id"]
open(os.environ["KILO_IDS"], "w").write(json.dumps({"moved": moved, "c": c}))
# A message Claude Code holds in its queue when kilod stops: it has not taken it, so it is kept to send again.
lost = connect({"attach": moved}); lost.makefile().readline()
lost.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "keep me queued"}}) + "\n").encode())
time.sleep(0.5); lost.close()
kept = json.load(open(os.path.dirname(os.environ["KILO_FAKE"]) + "/state/unheard.json"))
check("a message Claude Code has not taken is kept", [json.loads(u["line"])["message"]["content"] for u in kept.get(moved, [])] == ["keep me queued"])
PY
log_allowed && echo "ok   kilod logs what it allowed, in one line" || { echo "FAIL: no log line for the allowed check"; exit 1; }
# kilod again, as after a restart: the tabs are kept, and one with nothing said in it yet takes words.
systemctl --user stop "$unit"
check_left() { [ "$(pgrep -xf 'sleep 9999[89]' | wc -l)" = "$1" ]; }
check_left 0 && echo "ok   stopping kilod leaves nothing running" || { echo "FAIL: processes left after stop"; exit 1; }
start
KILO_UNIT=$unit KILO_FAKE=$work/claude python3 -I - <<'PY'
import json, os, socket, sys, time
path = os.environ["KILO_SOCKET"]; ids = json.load(open(os.environ["KILO_IDS"]))
def connect(hello):
    s = socket.socket(socket.AF_UNIX); s.connect(path); s.sendall((json.dumps(hello) + "\n").encode()); return s
def once(hello):
    s = connect(hello); line = s.makefile().readline(); s.close(); return json.loads(line)
def check(what, ok):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok: sys.exit(1)
watch = connect({"watch": True}); listed = json.loads(watch.makefile().readline())
check("the tabs come back after a restart", [t["id"] for t in listed["tabs"]] == [ids["moved"], ids["c"]])
follow = connect({"attach": ids["c"]}); lines = follow.makefile(); lines.readline()
follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "hi"}}) + "\n").encode())
said = [t for t in (json.loads(lines.readline())["type"] for _ in range(2)) if t != "user"][:1]
check("a tab with nothing said in it yet takes words after a restart", said == ["assistant"])
time.sleep(0.5)
resumed = open(os.path.dirname(os.environ["KILO_FAKE"]) + "/resumed").read().splitlines() if os.path.exists(os.path.dirname(os.environ["KILO_FAKE"]) + "/resumed") else []
check("the tab cut off in the middle of its work is told to go on, once", len(resumed) == 1)
queued = open(os.path.dirname(os.environ["KILO_FAKE"]) + "/queued").read().splitlines()
check("what it had not taken goes again after the restart, once, with the same id",
      len(queued) == 2 and json.loads(queued[0])["uuid"] == json.loads(queued[1])["uuid"])
check("and what it took is not kept", all(k != ids["c"] for k in json.load(open(os.path.dirname(os.environ["KILO_FAKE"]) + "/state/unheard.json"))))
check("and once it went on, it is busy no more", ids["moved"] not in json.loads(open(os.path.dirname(os.environ["KILO_FAKE"]) + "/state/busy.json").read()))
# The home conversation: one, whichever client asks, and kilod alone decides which.
state = os.path.dirname(os.environ["KILO_FAKE"]) + "/state/"
home = once({"home": True})[0]["id"]
check("home starts a conversation of its own", home not in (ids["moved"], ids["c"]) and json.load(open(state + "home.json"))["id"] == home)
check("with the strongest model picked", json.load(open(state + "picked.json"))[home]["model"] == "fable")
check("home is the same one when asked again", once({"home": True})[0]["id"] == home)
def voiced(session):
    # Whether the run of this conversation was started with the file that says how home speaks.
    for p in filter(str.isdigit, os.listdir("/proc")):
        try: args = open(f"/proc/{p}/cmdline", "rb").read().split(b"\0")
        except OSError: continue
        if len(args) > 1 and args[1] == os.environ["KILO_FAKE"].encode() and session.encode() in args:
            flags = [a.decode() for a in args]
            file = os.environ["KILO_FAKE"].replace("/claude", "/voice.md")
            # The file, and no snapshot of the system prompt: a conversation resumed hears the file too.
            return " --system-prompt-snapshot off --append-system-prompt-file " + file + " " in " " + " ".join(flags) + " "
    return None
def started(session):
    # The run is a shell for a moment before it is Claude Code: wait for it, but not for long.
    for _ in range(50):
        if voiced(session) is not None: break
        time.sleep(0.1)
    return voiced(session)
check("home alone is told how to speak", started(home) is True and voiced(ids["moved"]) is False)
check("kilod tells home something as itself", once({"notify_home": "tab x stopped", "from": "foreman"}) == {"ok": True})
time.sleep(0.5)
told = open(os.path.dirname(os.environ["KILO_FAKE"]) + "/internal").read().splitlines()
said = json.loads(told[-1])["message"]["content"] if told else ""
check("wrapped so it is never taken for the person's words",
      said.startswith('<kilo-internal from="foreman">') and "tab x stopped" in said)
def asked_pushes():
    import subprocess
    log = subprocess.run(["journalctl", "--user", "-u", os.environ["KILO_UNIT"], "--no-pager", "-q"], capture_output=True, text=True).stdout
    return log.count("push: a question in home")
# A question in home: what kilod has for home meanwhile is held, and goes once the question is answered.
inbox = os.path.dirname(os.environ["KILO_FAKE"]) + "/internal"
def internal(): return open(inbox).read().splitlines() if os.path.exists(inbox) else []
follow = connect({"attach": home}); lines = follow.makefile(); lines.readline()
follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "ask me"}}) + "\n").encode())
time.sleep(0.5)
screen = once({"screen": home})
check("home waits on the question, drawn as a form", screen.get("waiting") is True and screen["form"]["questions"][0]["question"] == "Which one?")
before = len(internal())
check("a message for home while it waits is held, not lost", once({"notify_home": "tab y stopped", "from": "foreman"}) == {"ok": True, "queued": True})
check("and a second one queues behind it", once({"notify_home": "tab z stopped", "from": "foreman"}) == {"ok": True, "queued": True})
mail = lambda items: once({"notify_home": "{n} new mail", "from": "mail", "gather": "mail", "items": items})
check("new mail while home waits gathers", mail(["m1", "m2"]) == {"ok": True, "queued": True} and mail(["m2", "m3"]) == {"ok": True, "queued": True})
time.sleep(0.3)
check("neither reaches Claude Code while the question waits", len(internal()) == before and len(json.load(open(state + "held.json"))) == 2)
check("an answer to a screen the person did not see is refused", once({"answer": home, "seen": "0", "answers": ["A"]}) == {"ok": False})
check("the answer to the screen seen is taken", once({"answer": home, "seen": screen["mark"], "answers": ["A"]}) == {"ok": True})
time.sleep(0.5)
answered = [json.loads(l)["response"] for l in open(os.path.dirname(os.environ["KILO_FAKE"]) + "/answers")]
time.sleep(1)
check("a question in home is told to the phone once, a question in another tab never", asked_pushes() == 1)
check("Claude Code gets it with the answer filled in",
      [r["response"]["updatedInput"]["answers"] for r in answered if r["request_id"] == "q1"] == [{"Which one?": "A"}])
check("home waits on nothing any more", once({"screen": home}).get("waiting") is False and once({"home": True})[0]["waiting"] is False)
time.sleep(1)
# Only the foreman's: a work tab that stopped meanwhile tells home too.
told = [l for l in internal()[before:] if 'from=\\"foreman\\"' in l]
check("what was held reached home after the answer, in order",
      ["tab y stopped" in json.loads(l)["message"]["content"] for l in told] == [True, False]
      and "tab z stopped" in json.loads(told[1])["message"]["content"] and json.load(open(state + "held.json")) == [])
mails = [json.loads(l)["message"]["content"] for l in internal()[before:] if 'from=\\"mail\\"' in l]
check("and reaches home as one message, each mail once", len(mails) == 1 and "3 new mail" in mails[0]
      and [w for w in mails[0].split() if w.startswith("m") and w[1:2].isdigit()] == ["m1", "m2", "m3"]
      and json.load(open(state + "gathered.json")) == {})
check("and the next one goes straight in", once({"notify_home": "tab w stopped", "from": "foreman"}) == {"ok": True})
time.sleep(1)
check("new mail to an idle home goes straight in", mail(["m4"]) == {"ok": True})
time.sleep(1)
follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "ask me"}}) + "\n").encode())
time.sleep(0.5)
again = once({"screen": home})
check("the same question asked again is not told twice", again.get("waiting") is True and asked_pushes() == 1)
once({"answer": home, "seen": again["mark"], "answers": ["B"]})
time.sleep(0.5)
check("and answered again", once({"screen": home}).get("waiting") is False)
follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "/clear"}}) + "\n").encode())
time.sleep(0.6)
cleared = once({"home": True})[0]["id"]
check("/clear moves home to the new conversation", cleared != home and json.load(open(state + "home.json"))["id"] == cleared)
follow.close()
tabs = json.loads(connect({"watch": True}).makefile().readline())["tabs"]
check("and starts no second one", [t["id"] for t in tabs] == [ids["moved"], ids["c"], cleared])
once({"close": cleared})
fresh = once({"home": True})[0]["id"]
check("a closed home with nothing kept of it starts anew", fresh not in (home, cleared))
check("and the new home is told how to speak too", started(fresh) is True)
# A work tab that stops tells home at once, with its last words; once, and not for a pause or background work.
def stops(tab): return [l for l in internal() if "分頁停下來了" in l and tab in l]
e = once({"create": True})["id"]
worker = connect({"attach": e}); worker.makefile().readline()
def say(words): worker.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": words}}) + "\n").encode())
say("hi"); time.sleep(1.2); say("hi")
time.sleep(1.2 + 0.8)
check("a pause shorter than the settle is no stop", stops(e) == [])
time.sleep(1.5)
told = stops(e)
check("a stop is told once, with the tab and its last words",
      len(told) == 1 and "All done: the report is here." in json.loads(told[0])["message"]["content"])
say("go background"); time.sleep(2.5)
check("a turn done with work in the background is no stop", len(stops(e)) == 1)
check("and home itself is never told of its own stops", all(fresh not in l for l in internal() if "分頁停下來了" in l))
worker.close(); once({"close": e})
# Models: one change for every open tab keeps what was written to the file by hand, and a model out of credits
# falls back with the same words, then is tried again later.
m = once({"create": True})["id"]
mf = connect({"attach": m}); mlines = mf.makefile(); mlines.readline()
kept = json.load(open(state + "picked.json"))
kept["edited-by-hand"] = {"model": "opus", "effort": "medium"}
json.dump(kept, open(state + "picked.json", "w"))
done = once({"models": {"model": "fable", "effort": "low", "retry": 1}})["ok"]
check("one change for every open tab answers for each", done.get(m) is True and done.get(fresh) is True)
after = json.load(open(state + "picked.json"))
check("and keeps what was written to the file by hand", after.get("edited-by-hand") == {"model": "opus", "effort": "medium"}
      and after[m]["model"] == "fable" and after[m]["effort"] == "low")
check("the default is still Fable", once({"models": True})["default"]["model"] == "fable")
credits = os.path.dirname(os.environ["KILO_FAKE"]) + "/credits"
def tried(): return open(credits).read().split() if os.path.exists(credits) else []
def running(tab): return [t for t in once({"models": True})["tabs"] if t["id"] == tab][0]
mf.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "need credits"}}) + "\n").encode())
time.sleep(1.5)
check("out of credits, the same words go again under the fallback, once", tried() == ["refused-fable", "answered-by-opus"])
check("it runs the fallback and still wants its own model", running(m)["wanted"] == "fable" and running(m)["running"] == "opus")
mf.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "need credits"}}) + "\n").encode())
time.sleep(1.5)
check("a while later the next message tries the wanted model first, and falls back again",
      tried() == ["refused-fable", "answered-by-opus", "refused-fable", "answered-by-opus"])
done = once({"models": {"model": "opus", "effort": "medium", "default": True}})["ok"]
check("everything to one model, as the new default", done.get(m) is True and once({"models": True})["default"]["model"] == "opus"
      and running(m)["running"] == "opus" and running(m)["fell_back"] is None)
mf.close(); once({"close": m})
for one in (ids["moved"], ids["c"], fresh): once({"close": one})
time.sleep(3.5)
PY
check_left 0 && echo "ok   no process is left" || { echo "FAIL: processes left"; exit 1; }
echo "kilod-check passed"
