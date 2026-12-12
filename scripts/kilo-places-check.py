#!/usr/bin/env python3
"""Checks kilo-places against made-up visits at made-up coordinates: a visit told twice, a visit still open, a
place's radius widened by accuracy, a day cut at midnight, a new spot seen on 2 days, and no data at all."""

import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
TZ = ZoneInfo("Asia/Taipei")
# Made-up spots, nowhere the owner goes: open sea east of Taiwan.
LAB = (23.00000, 123.00000)
DORM = (23.01000, 123.00000)  # about 1.1 km north
SHOP = (23.00000, 123.02000)  # about 2 km east, no name yet


def at(day, hour, minute=0):
    return dt.datetime(2026, 12, day, hour, minute, tzinfo=TZ).timestamp()


def uid(n):
    return f"00000000-0000-4000-8000-{n:012d}"


def visit(n, spot, arrival, departure, accuracy=30, dlat=0.0):
    return {"id": uid(n), "arrival": arrival, "departure": departure, "lat": spot[0] + dlat, "lon": spot[1],
            "accuracy": accuracy}


def main():
    failures = []

    def expect(what, ok):
        print(("ok   " if ok else "FAIL ") + what)
        if not ok:
            failures.append(what)

    with tempfile.TemporaryDirectory() as folder:
        env = dict(os.environ, KILO_PLACES_DIR=folder, KILO_PLACES_TZ="Asia/Taipei")

        def run(*args, now="2026-12-11T15:00"):
            p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-places"), *args, "--json", "--now", now],
                               env=env, capture_output=True, text=True)
            try:
                return p.returncode, json.loads(p.stdout) if p.stdout.strip() else None
            except json.JSONDecodeError:
                return p.returncode, p.stdout

        def place(*args):
            return subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-places"), "place", *args],
                                  env=env, capture_output=True, text=True).returncode

        code, _ = run("today")
        expect("no data exits 3", code == 3)
        expect("no data marks location wanted", os.path.exists(os.path.join(folder, "wanted")))

        rows = [
            # 12-10: the dorm overnight into 12-11, then the shop.
            visit(1, DORM, at(10, 22), at(11, 8, 30)),
            visit(2, SHOP, at(10, 18), at(10, 18, 40)),
            # 12-11: the shop again, then the lab: told at arrival, then again with its departure.
            visit(3, SHOP, at(11, 9), at(11, 9, 20), dlat=0.0003),
            visit(4, LAB, at(11, 10), None),
            visit(4, LAB, at(11, 10), at(11, 12)),
            # Back at the lab, 180 m off with 120 m accuracy: still the lab (100 m + accuracy). Still there.
            visit(5, LAB, at(11, 13), None, accuracy=120, dlat=0.0016),
            # A short stop: no new place.
            visit(6, (23.05, 123.05), at(11, 12, 20), at(11, 12, 25)),
        ]
        with open(os.path.join(folder, "visits.jsonl"), "w") as f:
            for r in rows:
                f.write(json.dumps(r) + "\n")

        expect("place add", place("add", "實驗室", "--lat", str(LAB[0]), "--lon", str(LAB[1])) == 0)
        expect("place add", place("add", "宿舍", "--lat", str(DORM[0]), "--lon", str(DORM[1])) == 0)
        expect("a place needs a coordinate", place("add", "x") == 2)
        code, places = run("places")
        expect("places lists the table", [p["name"] for p in places] == ["實驗室", "宿舍"])

        code, today = run("today")
        expect("today is cut at midnight, told once per visit, the open one running to now", today and [
            (r["from"], r["to"], r["place"]) for r in today] == [
            ("00:00", "08:30", "宿舍"), ("09:00", "09:20", None), ("10:00", "12:00", "實驗室"), ("12:20", "12:25", None),
            ("13:00", "now", "實驗室")])
        expect("an unnamed visit says how far the nearest place is", today and today[1].get("near", "").startswith("實驗室 2."))
        code, day = run("day", "2026-12-10")
        expect("a past day ends a stay past midnight at 24:00",
               [(r["from"], r["to"], r["place"]) for r in day] == [("18:00", "18:40", None), ("22:00", "24:00", "宿舍")])
        code, span = run("range", "2026-12-10", "2026-12-11")
        expect("range gives each day", [d["day"] for d in span] == ["2026-12-10", "2026-12-11"])

        code, new = run("new")
        expect("a spot stayed at on 2 days is new", len(new) == 1 and abs(new[0]["lat"] - SHOP[0]) < 0.001 and new[0]["days"] == 2)
        code, dry = run("dry-run")
        expect("the dry run tells the day and would ask about the new spot, and sends nothing",
               "宿舍" in dry["today"] and "實驗室" in dry["today"] and dry["would_ask"] and dry["sent"].startswith("nothing"))
        expect("place ignore", place("ignore", "--lat", str(SHOP[0]), "--lon", str(SHOP[1])) == 0)
        code, new = run("new")
        expect("an ignored spot is not asked about again", new == [])
        expect("place remove", place("remove", "宿舍") == 0)
        code, today = run("today")
        expect("a removed place no longer names its visits", today[0]["place"] is None)
        code, state = run("status")
        expect("status counts visits once each", state["visits"] == 6)

    if failures:
        print(f"{len(failures)} failed")
        return 1
    print("all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
