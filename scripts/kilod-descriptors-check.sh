#!/bin/bash
# Checks that kilod neither leaks descriptors nor stays deaf without them (issue #455), on a kilod of its own with a
# stand-in for Tailscale and one for Claude Code:
# - tabs opened, followed and closed again leave as many descriptors as before
# - with every descriptor taken, the listener says so, and takes the waiting caller once there is room
# - while none comes free, kilod leaves, and the next one listens, the tabs still running
# - home is told once at half of the limit
# Run on kilo after a build: scripts/kilod-descriptors-check.sh [path to kilod].
set -euo pipefail
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
kilod=$(realpath "${1:-.build/release/kilod}")
work=$(mktemp -d)
unit=kilo-descriptors-check-$$.service
cleanup() {
  systemctl --user stop "$unit" 2>/dev/null || true
  # A stopped kilod leaves its sessions running (KillMode=process): this fixture's go with it.
  pkill -9 -f "$work" 2>/dev/null || true
  [ -n "${KILO_CHECK_KEEP:-}" ] && { echo "kept $work"; return; }
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work/run" "$work/state" "$work/data"
mkdir -p "$work/home"
here=$(dirname "$0")
cp "$here/kilo-policy.json" "$work/state/policy.json"
cp "$here/fake-claude-tui.py" "$work/claude"
cp "$(dirname "$kilod")/kilo-tui" "$work/kilo-tui"
# This host as Tailscale would name it: an address on `lo` that no other kilod listens on, nor another of these checks.
address=127.45.$(($$ / 250 % 250 + 1)).$(($$ % 250 + 1))
cat > "$work/tailscale" <<TS
#!/bin/sh
[ "\$1" = status ] && echo '{"BackendState": "Running", "Self": {"UserID": 1, "TailscaleIPs": ["$address"]}}'
TS
chmod +x "$work/claude" "$work/kilo-tui" "$work/tailscale"
systemd-run --user --quiet --collect --unit "$unit" -p Delegate=yes -p KillMode=process -p Restart=always -p RestartSec=1 \
  -p LimitNOFILE=1024:4096 -E KILO_SOCKET="$work/run/kilo.sock" -E STATE_DIRECTORY="$work/state" -E XDG_DATA_HOME="$work/data" \
  -E KILO_TAILSCALE="$work/tailscale" -E KILO_TAILNET=lo -E KILO_DEAF_MOST=5 -E KILO_DESCRIPTORS_EVERY=1 \
  -E ZYX_CLAUDE="$work/claude" -E ZYX_ACCOUNTS= -E ZYX_HOME_VOICE="$work/none.md" -E ZYX_TUI="$work/kilo-tui" \
  -E KILO_CLAUDE_HOME="$work/home" -E KILO_PERSON_NAME=python3 -E KILO_TUI_CONFIRM=3 -E KILO_STOP_SETTLE=1 \
  "$kilod"
WORK=$work UNIT=$unit PHONE=$address python3 -I - <<'PY'
import collections, json, os, resource, socket, subprocess, sys, threading, time
work, unit = os.environ["WORK"], os.environ["UNIT"]
path, phone = work + "/run/kilo.sock", (os.environ["PHONE"], 9878)
def check(what, ok, more=""):
    print(("ok   " if ok else "FAIL ") + what, more, flush=True)
    if not ok:
        print(log()[-3000:]); sys.exit(1)
def until(test, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        if test(): return True
        time.sleep(0.1)
    return False
def log(): return subprocess.run(["journalctl", "--user", "-u", unit, "--no-pager", "-q", "-o", "cat"], capture_output=True, text=True).stdout
def pid(): return int(subprocess.run(["systemctl", "--user", "show", "-p", "MainPID", "--value", unit], capture_output=True, text=True).stdout or 0)
def held(of):
    kinds = collections.Counter()
    for fd in os.listdir(f"/proc/{of}/fd"):
        try: kinds["file" if (to := os.readlink(f"/proc/{of}/fd/{fd}")).startswith("/") else to.split(":")[0]] += 1
        except OSError: pass
    return kinds
def connect(hello):
    s = socket.socket(socket.AF_UNIX); s.connect(path); s.sendall((json.dumps(hello) + "\n").encode()); return s
def once(hello):
    s = connect(hello); line = s.makefile().readline(); s.close(); return json.loads(line)
def call(wait=5):
    # As the phone, with no token: any answer at all says that kilod took the connection.
    s = socket.socket(); s.settimeout(wait); s.connect(phone); s.sendall(b"GET /home HTTP/1.1\r\nHost: k\r\n\r\n"); return s
def answers(wait=5):
    try:
        s = call(wait); got = s.recv(100); s.close(); return got.startswith(b"HTTP/1.1")
    except OSError: return False
def allow(of, soft):
    try: resource.prlimit(of, resource.RLIMIT_NOFILE, (soft, 4096))
    except ProcessLookupError: pass
check("kilod listens for the phone", until(answers))
# Tabs come and go: each one's link to its kilo-tui is closed with it.
def tab():
    one = once({"create": True})["id"]
    follow = connect({"attach": one}); follow.makefile().readline()
    ran = until(lambda: one in running(), 25)
    follow.close(); once({"close": one}); return ran
def running():
    s = connect({"watch": True}); got = json.loads(s.makefile().readline()); s.close(); return got.get("running", [])
def round_of(count):
    ran = []
    threads = [threading.Thread(target=lambda: ran.append(tab())) for _ in range(count)]
    for t in threads: t.start()
    for t in threads: t.join()
    return ran
keep = once({"create": True})["id"]
connect({"attach": keep}).makefile().readline()
check("a tab that stays runs", until(lambda: keep in running()))
check("tabs open, run and close", all(round_of(2)))
time.sleep(5)
of = pid(); before = held(of)
check("many more do", all(round_of(8) + round_of(8) + round_of(8)))
until(lambda: held(of)["socket"] <= before["socket"], 20)
after = held(of)
check("24 closed tabs leave no descriptor open", sum(after.values()) <= sum(before.values()) + 3, f"{dict(before)} -> {dict(after)}")
# Every descriptor taken: the limit goes below what kilod holds, so the next one is refused as a full table refuses it.
allow(of, 3); waiting = call(20)
check("a listener with no descriptor left says so", until(lambda: "tailnet: CANNOT TAKE CONNECTIONS" in log(), 3))
allow(of, 1024); began = time.time()
check("and hears the phone once there is room", until(answers, 10), f"after {time.time() - began:.1f} s")
check("the caller that waited too", waiting.recv(100).startswith(b"HTTP/1.1"))
check("with the same kilod, which says it hears again", pid() == of and until(lambda: "tailnet: takes connections again" in log(), 3))
# None comes free: kilod leaves, and systemd's next one listens. Dispatch may end it a little sooner: its look at the
# workers (`_dispatch_workq_monitor_pools`) reads /proc, and traps when it cannot open it.
allow(of, 3); began = time.time(); call(20)
check("one that stays without leaves by itself", until(lambda: pid() not in (0, of), 15), f"after {time.time() - began:.1f} s")
check("and the next one listens", until(answers, 15), f"after {time.time() - began:.1f} s")
check("with its tab still running", until(lambda: keep in running(), 10))
# Half of the limit: home is told, once.
home = once({"home": True})[0]["id"]
connect({"attach": home}).makefile().readline()
check("home runs", until(lambda: home in running(), 25))
time.sleep(2)
of = pid(); allow(of, sum(held(of).values()) * 2 - 4)
told = lambda: [l for l in log().splitlines() if l.startswith("descriptors: ")]
check("half of the limit in use is told to home", until(told, 10), told()[-1] if told() else "")
time.sleep(3)
check("once", len(told()) == 1 and pid() == of)
restarts = subprocess.run(["systemctl", "--user", "show", "-p", "NRestarts", "--value", unit], capture_output=True, text=True).stdout.strip()
check("kilod ended only where it should", restarts == "1", f"restarts {restarts}")
PY
