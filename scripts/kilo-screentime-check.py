#!/usr/bin/env python3
"""Checks kilo-screentime against made-up marks: the total is the highest step, a mark sent twice counts once (its
first time kept), a day with none says so, the week has 7 days, and no data exits 3."""

import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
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
        state = os.path.join(root, "screentime")
        env = dict(os.environ, KILO_SCREENTIME_DIR=state, KILO_SOCKET=os.path.join(root, "none.sock"),
                   KILO_SCREENTIME_TZ="Asia/Taipei")

        def run(*args, now="2026-12-12"):
            return subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-screentime"), *args, "--json", "--now", now],
                                  env=env, capture_output=True, text=True, timeout=60)

        empty = run("today")
        expect("no marks exits 3", empty.returncode == 3)
        expect("the first run marks it wanted", os.path.exists(os.path.join(state, "wanted")))

        lines = [{"day": "2026-12-12", "minutes": m, "at": at(12, 8) + m * 120} for m in range(15, 136, 15)]
        lines.append({"day": "2026-12-12", "minutes": 60, "at": at(12, 23)})  # sent again later
        lines.append({"day": "2026-12-10", "minutes": 30, "at": at(10, 9)})
        with open(os.path.join(state, "marks.jsonl"), "w") as f:
            f.write("not json\n")
            for line in lines:
                f.write(json.dumps(line) + "\n")

        today = json.loads(run("today").stdout)
        expect("today is at least the highest step", today["at_least"] == 135 and today["under"] == 150)
        expect("an hour passed twice keeps its first time", today["hours"][0] == {"minutes": 60, "at": "10:00"})
        expect("2 whole hours", [h["minutes"] for h in today["hours"]] == [60, 120])
        none = json.loads(run("day", "2026-12-11").stdout)
        expect("a day with none says so", none["at_least"] == 0 and none["hours"] == [])
        week = json.loads(run("week").stdout)
        expect("the week is 7 days, oldest first", [d["day"] for d in week][0] == "2026-12-06" and len(week) == 7)
        expect("the week holds each day's total", [d["at_least"] for d in week][-3:] == [30, 0, 135])
        text = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-screentime"), "today", "--now", "2026-12-12"],
                              env=env, capture_output=True, text=True, timeout=60).stdout
        expect("the words say at least and under", "至少 2 小時 15 分，不到 2 小時 30 分" in text)

    if failures:
        print(f"{len(failures)} failed")
        return 1
    print("all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
