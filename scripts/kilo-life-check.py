#!/usr/bin/env python3
"""Checks kilo-life against made-up ledgers at made-up coordinates (open sea east of Taiwan): 2 named places and an
unnamed one, a ride and a walk between them, a visit older than 7 days, steps, exercise, resting heart rate and a
night's sleep, points on the way from the dorm to the lab (one twice, one too coarse, one still at the lab's door); and
no data at all, which must still answer the shape the apps read."""

import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
TZ = ZoneInfo("Asia/Taipei")
LAB = (23.00000, 123.00000)
DORM = (23.01000, 123.00000)  # about 1.1 km north
SHOP = (23.00000, 123.02000)  # about 2 km east, no name


def at(day, hour, minute=0, second=0):
    return dt.datetime(2026, 12, day, hour, minute, second, tzinfo=TZ).timestamp()


def uid(n):
    return f"00000000-0000-4000-8000-{n:012d}"


def write(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")


def main():
    failures = []

    def expect(what, ok):
        print(("ok   " if ok else "FAIL ") + what)
        if not ok:
            failures.append(what)

    with tempfile.TemporaryDirectory() as root:
        env = dict(os.environ, STATE_DIRECTORY=root, KILO_PLACES_DIR=os.path.join(root, "location"),
                   KILO_MOTION_DIR=os.path.join(root, "motion"), KILO_HEALTH_DIR=os.path.join(root, "health"))

        def run(*args, now="2026-12-11T15:00"):
            p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-life"), *args, "--now", now],
                               env=env, capture_output=True, text=True)
            return p.returncode, p.stdout, p.stderr

        code, out, err = run("--json")
        empty = json.loads(out) if code == 0 else {}
        expect("no data answers 0", code == 0)
        expect("no data: empty trail and places", empty.get("trail") == [] and empty.get("places") == [])
        expect("no data: 7 days, each with its date alone", [list(d) for d in empty.get("week", [])] == [["day"]] * 7)
        expect("no data: today has no made-up zero", empty.get("today") == {})

        os.makedirs(env["KILO_PLACES_DIR"])
        with open(os.path.join(env["KILO_PLACES_DIR"], "places.json"), "w") as f:
            json.dump([{"name": "實驗室", "lat": LAB[0], "lon": LAB[1], "radius": 100, "emoji": "🧪"},
                       {"name": "宿舍", "lat": DORM[0], "lon": DORM[1], "radius": 100}], f)
        write(os.path.join(env["KILO_PLACES_DIR"], "visits.jsonl"), [
            # Older than the 7 days: neither a place nor a leg.
            {"id": uid(1), "arrival": at(1, 9), "departure": at(1, 18), "lat": SHOP[0], "lon": SHOP[1], "accuracy": 30},
            {"id": uid(2), "arrival": at(10, 0), "departure": at(11, 8, 30), "lat": DORM[0], "lon": DORM[1], "accuracy": 30},
            {"id": uid(3), "arrival": at(11, 8, 50), "departure": at(11, 12), "lat": LAB[0], "lon": LAB[1], "accuracy": 30},
            {"id": uid(4), "arrival": at(11, 12, 30), "departure": at(11, 13), "lat": SHOP[0], "lon": SHOP[1], "accuracy": 30},
            # A position the system made more exact a second later, 300 m off: from it to the lab is a jitter, no leg.
            {"id": uid(6), "arrival": at(11, 13, 19, 59), "departure": at(11, 13, 20), "lat": 23.00270, "lon": 123.00000, "accuracy": 30},
            # Still there: runs to now.
            {"id": uid(5), "arrival": at(11, 13, 20), "departure": None, "lat": LAB[0], "lon": LAB[1], "accuracy": 30},
        ])
        write(os.path.join(env["KILO_PLACES_DIR"], "points.jsonl"), [
            {"at": at(11, 8, 35), "lat": 23.00750, "lon": 123.00300, "accuracy": 65},
            {"at": at(11, 8, 40), "lat": 23.00400, "lon": 123.00400, "accuracy": 65},
            # The same page sent again.
            {"at": at(11, 8, 40), "lat": 23.00400, "lon": 123.00400, "accuracy": 65},
            # A cell tower's guess: no spike.
            {"at": at(11, 8, 45), "lat": 23.03000, "lon": 123.03000, "accuracy": 1500},
            # A bad fix: 30 km off a minute later, faster than any car.
            {"at": at(11, 8, 41), "lat": 23.30000, "lon": 123.00400, "accuracy": 65},
            # Already at the lab's door.
            {"at": at(11, 8, 48), "lat": 23.00020, "lon": 123.00000, "accuracy": 30},
        ])
        motion = os.path.join(env["KILO_MOTION_DIR"], "motion.jsonl")
        write(motion, [
            {"start": at(11, 8), "kinds": ["stationary"], "confidence": 2},
            {"start": at(11, 8, 30), "kinds": ["automotive"], "confidence": 2},
            {"start": at(11, 8, 50), "kinds": ["stationary"], "confidence": 2},
            {"start": at(11, 12), "kinds": ["walking"], "confidence": 2},
            {"start": at(11, 12, 30), "kinds": ["stationary"], "confidence": 2},
        ])
        os.utime(motion, (at(11, 15), at(11, 15)))
        health = env["KILO_HEALTH_DIR"]
        write(os.path.join(health, "hours.jsonl"), [
            {"kind": "steps", "start": at(11, 9), "sum": 4000},
            {"kind": "steps", "start": at(11, 12), "sum": 2500},
            {"kind": "steps", "start": at(10, 12), "sum": 9000},
            {"kind": "exercise", "start": at(11, 12), "sum": 25},
            {"kind": "restingHeart", "start": at(11, 6), "avg": 57.6, "min": 55, "max": 60},
        ])
        write(os.path.join(health, "samples.jsonl"), [
            {"id": uid(10), "kind": "sleep", "start": at(11, 0, 30), "end": at(11, 7), "value": "core", "source": "watch"},
        ])

        code, out, err = run("--json")
        life = json.loads(out) if code == 0 else {}
        expect("data answers 0", code == 0)
        trail = life.get("trail", [])
        expect("3 legs in the 7 days: no leg for a jitter faster than a car", len(trail) == 3)
        expect("dorm to lab is a ride", trail and trail[0]["mode"] == "ride")
        expect("lab to the shop is a walk", len(trail) > 1 and trail[1]["mode"] == "walk")
        ride = trail[0]["points"] if trail else []
        expect("dorm to lab bends through its 2 points, in time order, not the bad fix",
               ride == [{"lat": DORM[0], "lon": DORM[1]}, {"lat": 23.0075, "lon": 123.003},
                        {"lat": 23.004, "lon": 123.004}, {"lat": LAB[0], "lon": LAB[1]}])
        expect("a leg with no points is a straight line", all(len(leg["points"]) == 2 for leg in trail[1:]))
        places = life.get("places", [])
        names = [p.get("name") for p in places]
        expect("the dorm stayed longest, first", names[:1] == ["宿舍"])
        expect("the lab's 2 stays are one place", names.count("實驗室") == 1)
        expect("the unnamed shop and the jitter have no name", sum(1 for p in places if "name" not in p) == 2)
        lab = next((p for p in places if p.get("name") == "實驗室"), {})
        dorm = next((p for p in places if p.get("name") == "宿舍"), {})
        expect("a place's own emoji wins", lab.get("emoji") == "🧪")
        expect("else an emoji by a word in its name", dorm.get("emoji") == "🛏️")
        expect("an unnamed place has no emoji", all("emoji" not in p for p in places if "name" not in p))
        expect("the lab: 3:10 and 1:40 to now", abs(lab.get("hours", 0) - 4.8) < 0.1)
        today = life.get("today", {})
        expect("today's steps", today.get("steps") == 6500)
        expect("today's exercise", today.get("exercise") == 25)
        expect("last night's sleep", today.get("sleep") == 390)
        expect("resting heart rate", today.get("restingHeart") == 58)
        expect("20 minutes by car, 30 on foot", today.get("ride") == 20 and today.get("walk") == 30)
        expect("4 places today (the jitter's 1 second too)", today.get("places") == 4)
        week = life.get("week", [])
        expect("week ends today", len(week) == 7 and week[-1]["day"] == "2026-12-11")
        expect("yesterday's steps in the week", week and week[-2].get("steps") == 9000)

        code, out, err = run()
        expect("words count the legs and the bent ones", code == 0 and "3 段，1 段有途中的點" in out)

        places = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-places"), "status", "--json",
                                 "--now", "2026-12-11T15:00"], env=env, capture_output=True, text=True)
        status = json.loads(places.stdout) if places.returncode == 0 else {}
        expect("kilo-places status counts 5 points, the one sent twice once", status.get("points") == 5)

    if failures:
        print(f"\n{len(failures)} failed")
        return 1
    print("\nall passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
