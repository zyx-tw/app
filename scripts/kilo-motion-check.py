#!/usr/bin/env python3
"""Checks kilo-motion against made-up motion changes and a fake kilod socket: the kinds the flags make, a change sent
twice, a flicker, a gap the phone never sent, a day cut at midnight, and `sync` with and without a new page."""

import datetime as dt
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
TZ = ZoneInfo("Asia/Taipei")


def at(day, hour, minute=0):
    return dt.datetime(2026, 12, day, hour, minute, tzinfo=TZ).timestamp()


def main():
    failures = []

    def expect(what, ok):
        print(("ok   " if ok else "FAIL ") + what)
        if not ok:
            failures.append(what)

    with tempfile.TemporaryDirectory() as root:
        state = os.path.join(root, "motion")
        sock = os.path.join(root, "kilo.sock")
        env = dict(os.environ, KILO_MOTION_DIR=state, KILO_SOCKET=sock, KILO_MOTION_TZ="Asia/Taipei")
        data = os.path.join(state, "motion.jsonl")

        def run(*args, now="2026-12-12T12:00"):
            return subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-motion"), *args, "--json", "--now", now],
                                  env=env, capture_output=True, text=True, timeout=60)

        p = run("today")
        expect("no motion yet exits 3 and says so", p.returncode == 3 and "No motion yet" in p.stderr)
        expect("asking marks motion as wanted", os.path.exists(os.path.join(state, "wanted")))

        changes = [
            {"start": at(10, 22, 0), "kinds": ["stationary"], "confidence": 2},
            {"start": at(11, 8, 0), "kinds": ["walking"], "confidence": 2},
            {"start": at(11, 8, 0), "kinds": ["walking"], "confidence": 2},  # sent again: one change
            {"start": at(11, 8, 10), "kinds": ["stationary"], "confidence": 2},  # 1 minute: a flicker
            {"start": at(11, 8, 11), "kinds": ["walking"], "confidence": 2},
            {"start": at(11, 8, 20), "kinds": ["automotive", "stationary"], "confidence": 2},  # a red light
            {"start": at(11, 8, 50), "kinds": ["cycling"], "confidence": 1},
            {"start": at(11, 9, 0), "kinds": ["running"], "confidence": 0},  # low: unknown
            {"start": at(11, 9, 10), "kinds": [], "confidence": 2},  # no flag: unknown
            {"start": at(11, 9, 20), "kinds": ["stationary"], "confidence": 2},
        ]
        with open(data, "w") as f:
            for c in changes:
                f.write(json.dumps(c) + "\n")
        os.utime(data, (at(12, 8), at(12, 8)))  # kilod took the last page at 08:00 on the 12th

        p = run("day", "2026-12-11")
        day = json.loads(p.stdout)
        line = [(s["from"], s["to"], s["kind"]) for s in day]
        expect("a span from the day before starts the day at midnight", line[0] == ("00:00", "08:00", "still"))
        expect("a change sent twice and a 1-minute flicker leave one walk", ("08:00", "08:20", "walking") in line)
        expect("automotive and stationary together is driving", ("08:20", "08:50", "driving") in line)
        expect("cycling at medium confidence is cycling", ("08:50", "09:00", "cycling") in line)
        expect("low confidence and no flag are one unknown span", ("09:00", "09:20", "unknown") in line)
        expect("the last change lasts to midnight, the day is cut there", line[-1] == ("09:20", "24:00", "still"))
        expect("minutes are counted", next(s for s in day if s["kind"] == "driving")["minutes"] == 30)

        p = run("day", "2026-12-12")
        last = json.loads(p.stdout)[-1]
        expect("the last change lasts only to the phone's last page, not to now", (last["to"], last["kind"]) == ("08:00", "still"))

        with open(data, "a") as f:
            f.write(json.dumps({"start": at(15, 9), "kinds": ["walking"], "confidence": 2}) + "\n")
        os.utime(data, (at(15, 10), at(15, 10)))
        p = run("range", "2026-12-12", "2026-12-15", now="2026-12-15T12:00")
        days = {d["day"]: d["timeline"] for d in json.loads(p.stdout)}
        expect("a gap the phone never sent turns unknown after 24 hours",
               [(s["from"], s["to"], s["kind"]) for s in days["2026-12-12"]] == [("00:00", "09:20", "still"), ("09:20", "24:00", "unknown")]
               and [s["kind"] for s in days["2026-12-13"]] == ["unknown"] and days["2026-12-15"][-1]["kind"] == "walking")
        expect("range gives every day", sorted(days) == ["2026-12-12", "2026-12-13", "2026-12-14", "2026-12-15"])

        status = json.loads(run("status", now="2026-12-15T12:00").stdout)
        expect("status counts the changes once each", status["changes"] == len(changes))

        # A fake kilod: answers the wake, and the phone sends a page (or not) when told to.
        woke, send = [], [True]
        server = socket.socket(socket.AF_UNIX)
        server.bind(sock)
        server.listen()

        def serve():
            while True:
                try:
                    conn, _ = server.accept()
                except OSError:
                    return
                woke.append(json.loads(conn.recv(4096)))
                if send[0]:
                    with open(data, "a") as f:
                        f.write(json.dumps({"start": at(15, 11), "kinds": ["stationary"], "confidence": 2}) + "\n")
                    os.utime(data, None)
                conn.sendall(b'{"status": 200}\n')
                conn.close()

        threading.Thread(target=serve, daemon=True).start()
        p = run("sync", "--wait", "5", now="2026-12-15T12:00")
        expect("sync wakes the phone and exits 0 on a new page", p.returncode == 0 and woke == [{"wake": True, "background": True}]
               and json.loads(p.stdout)["kept"] == len(changes) + 1)
        send[0] = False
        p = run("sync", "--wait", "1", now="2026-12-15T12:00")
        expect("sync with nothing new exits 4", p.returncode == 4 and len(woke) == 2)
        server.close()

        p = run("day", "2026-12-15", now="2026-12-15T12:00")
        expect("no output names a coordinate or anything but kinds and times",
               set(json.loads(p.stdout)[0]) == {"from", "to", "kind", "what", "minutes", "start", "end"})

    if failures:
        print(f"{len(failures)} failed")
        return 1
    print("all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
