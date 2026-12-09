#!/bin/bash
# Checks how kilod meets usage limits, with two made-up accounts and a stand-in Claude Code under each: a refused
# turn goes on under the free account, a limit kept for an account that has in truth lifted is read again and
# set right, and with every account at its limit the tab shows Limited, home hears of it, and the turn goes on
# by itself when the soonest limit lifts. Run on kilo after a build: scripts/kilod-limit-check.sh [path to kilod].
#
# The stand-in reads `full/<account>`: "<resetsAt it says when it refuses> <when the account's usage says it
# lifts>", in seconds since 1970. A turn whose words hold "hit limit" is refused while the second is ahead, with
# the first as its resetsAt. One whose words hold "quiet limit" is refused the same way with no rate_limit_event:
# the turn only ends with Claude Code's words for a limit.
set -euo pipefail
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
kilod=$(realpath "${1:-.build/release/kilod}")
work=$(mktemp -d)
unit=kilo-limit-check-$$.service
cleanup() {
  systemctl --user stop "$unit" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work/run" "$work/full"
cat > "$work/claude-as" <<'AS'
#!/bin/bash
export ACCOUNT=$1
shift
exec "$(dirname "$0")/claude" "$@"
AS
cat > "$work/claude" <<'FAKE'
#!/bin/bash
dir=$(dirname "$0")
acct=${ACCOUNT:-none}
said() { refuse=0; real=0; [ -f "$dir/full/$acct" ] && read -r refuse real < "$dir/full/$acct"; return 0; }
request() { sed -E 's/.*"request_id":"([^"]+)".*/\1/' <<<"$1"; }
while IFS= read -r line; do
  case "$line" in
    *'"get_usage"'*) said; id=$(request "$line")
      if [ "$real" -gt "$(date +%s)" ]; then util=100; at="\"$(date -u -d "@$real" +%Y-%m-%dT%H:%M:%S).476355+00:00\""; else util=0; at=null; fi
      echo "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":{\"rate_limits\":{\"five_hour\":{\"utilization\":$util,\"resets_at\":$at},\"seven_day\":{\"utilization\":10,\"resets_at\":null}}}}}"
      continue;;
    *'"control_request"'*) id=$(request "$line")
      echo "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":{}}}"
      continue;;
  esac
  case "$line" in
    *'"type":"user"'*)
      uuid=$(sed -E 's/.*"uuid":"([^"]+)".*/\1/' <<<"$line")
      echo "{\"type\":\"user\",\"isReplay\":true,\"uuid\":\"$uuid\",\"message\":{\"role\":\"user\",\"content\":\"\"}}"
      said
      case "$line" in
        *'kilo-internal'*) echo "$line" >> "$dir/internal"
          echo '{"type":"result","subtype":"success"}';;
        *'hit limit'*|*'Continue from where'*)
          if [ "$real" -gt "$(date +%s)" ]; then
            echo "refused-$acct" >> "$dir/answers"
            echo "{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"rejected\",\"resetsAt\":$refuse}}"
            echo '{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"model":"<synthetic>","content":[{"type":"text","text":"You have hit your limit"}]}}'
            echo '{"type":"result","subtype":"success","is_error":true,"result":"You'"'"'ve hit your 5-hour limit · resets 5am (UTC)"}'
          else
            echo "answered-by-$acct" >> "$dir/answers"
            echo '{"type":"assistant","message":{"model":"claude-opus-5-5","content":[{"type":"text","text":"ok"}]}}'
            echo '{"type":"result","subtype":"success","result":"ok"}'
          fi;;
        *'quiet limit'*)
          if [ "$real" -gt "$(date +%s)" ]; then
            echo "refused-$acct" >> "$dir/answers"
            echo '{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"model":"<synthetic>","content":[{"type":"text","text":"You have hit your limit"}]}}'
            echo '{"type":"result","subtype":"success","is_error":true,"result":"You'"'"'ve hit your 5-hour limit · resets 5am (UTC)"}'
          else
            echo "answered-by-$acct" >> "$dir/answers"
            echo '{"type":"assistant","message":{"model":"claude-opus-5-5","content":[{"type":"text","text":"ok"}]}}'
            echo '{"type":"result","subtype":"success","result":"ok"}'
          fi;;
        *) echo '{"type":"assistant","message":{"model":"claude-opus-5-5","content":[{"type":"text","text":"hi"}]}}'
          echo '{"type":"result","subtype":"success","result":"hi"}';;
      esac;;
  esac
done
FAKE
chmod +x "$work/claude" "$work/claude-as"
export KILO_SOCKET=$work/run/kilo.sock
rm -f "$KILO_SOCKET"
systemd-run --user --quiet --collect --unit "$unit" -p Delegate=yes \
  -E KILO_SOCKET="$KILO_SOCKET" -E STATE_DIRECTORY="$work/state" -E ZYX_CLAUDE_AS="$work/claude-as" \
  -E ZYX_ACCOUNTS="a b" -E ZYX_HOME_VOICE="$work/none.md" -E KILO_STOP_SETTLE=1 -E KILO_LIMIT_MARGIN=1 -E KILO_LIMIT_RECHECK=2 \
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
def until(ok, seconds=15):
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

# Every account at its limit: the tab shows Limited until the soonest lifts, then goes on by itself.
full("a", 6, 6); full("b", 6, 6)
say("hit limit 4")
check("with every account at its limit the tab is Limited, with when", until(lambda: tab(t).get("status") == "Limited" and tab(t).get("limited", 0) > time.time() * 1000))
check("and not working", tab(t).get("working") is False)
check("pool exhaustion does not prompt the home model", (time.sleep(1), "所有帳號額度都用完" not in told())[1])
check("it goes on by itself once the limit lifts", until(lambda: answers()[-1:] in (["answered-by-a"], ["answered-by-b"]) and answers()[-2:-1] in (["refused-a"], ["refused-b"]), 20))
check("it is no longer Limited", until(lambda: tab(t).get("status") != "Limited"))
check("home hears that it went on", until(lambda: "額度恢復" in told()))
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
