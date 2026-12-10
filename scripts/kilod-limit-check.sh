#!/bin/bash
# Checks how kilod meets usage limits, with two made-up accounts and a stand-in Claude Code under each: a refused
# turn goes on under the free account, a limit kept for an account that has in truth lifted is read again and
# set right, and with every account at its limit the tab shows Limited, home hears of it, and the turn goes on
# by itself when the soonest limit lifts. Run on kilo after a build: scripts/kilod-limit-check.sh [path to kilod].
#
# The stand-in (scripts/fake-claude-tui.py) reads `full/<account>`: "<when a refusal says it lifts> <when the
# account's usage says it lifts>", in seconds since 1970. A turn whose words hold "hit limit" or "quiet limit" is
# refused while the second is ahead, with Claude Code's words for a limit, as the interactive mode tells it.
set -euo pipefail
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
kilod=$(realpath "${1:-.build/release/kilod}")
work=$(mktemp -d)
unit=kilo-limit-check-$$.service
cleanup() {
  systemctl --user stop "$unit" 2>/dev/null || true
  [ -n "${KILO_CHECK_KEEP:-}" ] && { echo "kept $work"; return; }
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work/run" "$work/full"
# The policy kilo-install.sh writes: the one place kilod learns a model's name from.
mkdir -m 700 "$work/state"
cp "$(dirname "$0")/kilo-policy.json" "$work/state/policy.json"
cat > "$work/claude-as" <<'AS'
#!/bin/bash
export ACCOUNT=$1
shift
exec "$(dirname "$0")/claude" "$@"
AS
# Claude Code's interactive mode as a stand-in, run through kilo-tui as kilod runs every tab; `-p` only reads usage.
cp "$(dirname "$0")/fake-claude-tui.py" "$work/claude"
chmod +x "$work/claude" "$work/claude-as"
mkdir -p "$work/home"
export KILO_SOCKET=$work/run/kilo.sock
rm -f "$KILO_SOCKET"
systemd-run --user --quiet --collect --unit "$unit" -p Delegate=yes \
  -E KILO_SOCKET="$KILO_SOCKET" -E STATE_DIRECTORY="$work/state" -E ZYX_CLAUDE_AS="$work/claude-as" \
  -E ZYX_ACCOUNTS="a b" -E ZYX_HOME_VOICE="$work/none.md" -E KILO_STOP_SETTLE=1 -E KILO_PERSON_NAME=python3 -E KILO_LIMIT_MARGIN=1 -E KILO_LIMIT_RECHECK=2 -E KILO_MOVE_GAP=2 \
  -E KILO_CLAUDE_HOME="$work/home" -E KILO_TUI_CONFIRM=10 -E KILO_LIMIT_POLL=4 \
  "$kilod"
for _ in $(seq 50); do [ -S "$KILO_SOCKET" ] && break; sleep 0.1; done
WORK=$work python3 -I - <<'PY'
import json, os, socket, sys, threading, time
work = os.environ["WORK"]; path = work + "/run/kilo.sock"
def connect(hello):
    s = socket.socket(socket.AF_UNIX); s.connect(path); s.sendall((json.dumps(hello) + "\n").encode()); return s
def once(hello):
    s = connect(hello); line = s.makefile().readline(); s.close(); return json.loads(line)
heard = []
watch = connect({"watch": True})
threading.Thread(target=lambda: [heard.append(json.loads(l)) for l in watch.makefile()], daemon=True).start()
def check(what, ok):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        for name in ("answers", "internal"):
            if os.path.exists(f"{work}/{name}"): print(name + ":", open(f"{work}/{name}").read()[-1500:])
        sys.exit(1)
def full(account, refuse, real):
    now = int(time.time())
    open(f"{work}/full/{account}", "w").write(f"{now + refuse} {now + real}")
def answers(): return open(f"{work}/answers").read().split() if os.path.exists(f"{work}/answers") else []
def told(): return open(f"{work}/internal").read() if os.path.exists(f"{work}/internal") else ""
def until(ok, seconds=40):
    end = time.time() + seconds
    while time.time() < end:
        if ok(): return True
        time.sleep(0.2)
    return ok()
def tab(id):
    found = [t for t in (heard[-1]["tabs"] if heard else []) if t["id"] == id]
    return found[0] if found else {}
home = once({"home": True})[0]["id"]
t = once({"create": True})["id"]
follow = connect({"attach": t}); lines = follow.makefile(); lines.readline()
def say(words): follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": words}}) + "\n").encode())

full("a", 3, 3)
say("hit limit 1")
check("refused under a, the same words go on under b", until(lambda: answers()[-2:] == ["refused-a", "answered-by-b"]))
check("home hears which tab, which account and that it moved", until(lambda: "在 a 額度用完" in told() and "已換到 b" in told()))
time.sleep(3.5)

# b refuses and says it lifts in ten minutes, yet it lifts in three seconds; a is free again.
full("b", 600, 3)
say("hit limit 2")
check("refused under b, it goes on under a, free again", until(lambda: answers()[-2:] == ["refused-b", "answered-by-a"]))
time.sleep(3.5)

# a refuses for good; b is still held at its limit here, but its usage is read again and says free.
full("a", 600, 600)
say("hit limit 3")
check("a limit kept for b is read again, and the turn goes on under b", until(lambda: answers()[-2:] == ["refused-a", "answered-by-b"]))
check("a refusal handled once is not handled again when the turn ends", (time.sleep(3), answers()[-2:] == ["refused-a", "answered-by-b"])[1])

# The turn ends at b's limit with no rate_limit_event (12-07 04:05): kilod looks again and moves it to a, free.
full("a", 0, 0); full("b", 600, 600)
say("quiet limit 5")
check("a turn that just ended at a limit goes on under the free account", until(lambda: answers()[-2:] == ["refused-b", "answered-by-a"]))
check("home hears of that one too", until(lambda: told().count("在 b 額度用完") == 2))
check("and no notice that the tab stopped at the limit", "分頁停下來了" not in told() or "hit your" not in told())

# Every account at its limit: every account's usage is read before a move, so the tab goes to none of them and
# shows Limited until the soonest lifts, then goes on by itself.
full("a", 15, 15); full("b", 15, 15)
say("hit limit 4")
check("with every account at its limit the tab is Limited, with when", until(lambda: tab(t).get("status") == "Limited" and tab(t).get("limited", 0) > time.time() * 1000))
check("and not working", tab(t).get("working") is False)
check("pool exhaustion does not prompt the home model", (time.sleep(1), "所有帳號額度都用完" not in told())[1])
check("it goes on by itself once the limit lifts", until(lambda: answers()[-1:] in (["answered-by-a"], ["answered-by-b"]) and answers()[-2:-1] in (["refused-a"], ["refused-b"]), 20))
check("it is no longer Limited", until(lambda: tab(t).get("status") != "Limited"))
check("home hears that it went on", until(lambda: "額度恢復" in told()))
check("and it never went to an account at its limit meanwhile", answers().count("refused-a") + answers().count("refused-b") <= 6)

# Every account at its limit for ten minutes, then one is reset by hand: the usage read every poll sees it, and the
# tab goes on long before the limit's own time, with home told once.
full("a", 600, 600); full("b", 600, 600)
say("hit limit 6")
check("held for ten minutes, the tab is Limited", until(lambda: tab(t).get("status") == "Limited"))
recovered = told().count("額度恢復")
full("b", 0, 0)
check("an account reset by hand is seen at the next read, and the tab goes on there", until(lambda: answers()[-1:] == ["answered-by-b"], 30))
check("home hears it went on, once", (time.sleep(6), told().count("額度恢復") == recovered + 1)[1])

# A model's own weekly share used up under a: the tab that runs that model goes on under b; a still runs the rest.
once({"models": {"model": "fable", "retry": 9999}})
full("a", 0, 0); full("b", 600, 600)
say("hit limit 7")
check("first the tab goes to a", until(lambda: answers()[-1:] == ["answered-by-a"], 40))
open(f"{work}/full/a.model", "w").write("Fable")
full("b", 0, 0)
say("hit limit 8")
check("a tab on a model whose share is used up goes on under the other account",
      until(lambda: answers()[-2:] == ["refused-a-fable", "answered-by-b"], 40))
def kept():
    load = lambda name: json.load(open(f"{work}/state/{name}")) if os.path.exists(f"{work}/state/{name}") else {}
    return load("scoped.json"), load("limited.json")
# A refusal first holds the whole account for a moment, until its usage is read: then only the model's share stays.
check("the share is kept for that model alone, and the account stays free",
      until(lambda: "Fable" in kept()[0].get("a", {}) and kept()[1].get("a", 0) < time.time(), 30))
os.remove(f"{work}/full/a.model")
# Home's own refusal stays parked even when a background trigger tries to wake it.
full("a", 600, 600); full("b", 600, 600)
home_follow = connect({"attach": home})
home_follow.makefile().readline()
home_follow.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": "hit limit home"}}) + "\n").encode())
check("home can itself reach Limited", until(lambda: tab(home).get("status") == "Limited"))
check("a background trigger is queued while home is Limited",
      once({"notify_home": "hold this until recovery", "from": "foreman"}).get("queued") is True)
check("home stays Limited and receives no trigger or pool-exhaustion prompt",
      (time.sleep(3), tab(home).get("status") == "Limited" and
       "hold this until recovery" not in told() and "所有帳號額度都用完" not in told())[1])
home_follow.close()
follow.close()
for one in (t, home): once({"close": one})
PY
echo "kilod-limit-check passed"
