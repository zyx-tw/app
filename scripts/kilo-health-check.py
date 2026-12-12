#!/usr/bin/env python3
"""Checks kilo-health against made-up data: overlapping sources, a night across midnight, an hour sent again,
a deleted sample, and no data at all."""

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


def write(folder, name, rows):
    with open(os.path.join(folder, name), "a") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")


def run(folder, *args):
    env = dict(os.environ, KILO_HEALTH_DIR=folder, KILO_HEALTH_TZ="Asia/Taipei")
    p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-health"), *args, "--json", "--today", "2026-12-11"],
                       env=env, capture_output=True, text=True)
    return p.returncode, (json.loads(p.stdout) if p.stdout.strip() else None)


def uid(n):
    return f"00000000-0000-4000-8000-{n:012d}"


def main():
    failures = []

    def expect(what, ok):
        print(("ok   " if ok else "FAIL ") + what)
        if not ok:
            failures.append(what)

    with tempfile.TemporaryDirectory() as folder:
        code, _ = run(folder, "sleep")
        expect("no data exits 3", code == 3)
        expect("no data marks Health wanted", os.path.exists(os.path.join(folder, "wanted")))

        watch, phone = "com.apple.health.WATCH", "com.apple.health.PHONE"
        write(folder, "samples.jsonl", [
            # The night of 12-10 to 12-11, across midnight: in bed 23:30 to 07:30.
            {"kind": "sleep", "id": uid(1), "start": at(10, 23, 30), "end": at(11, 7, 30), "value": "inBed", "source": phone, },
            # The Watch's stages: 23:45 to 07:15, an awake gap 03:00 to 03:15.
            {"kind": "sleep", "id": uid(2), "start": at(10, 23, 45), "end": at(11, 1, 0), "value": "core", "source": watch},
            {"kind": "sleep", "id": uid(3), "start": at(11, 1, 0), "end": at(11, 3, 0), "value": "deep", "source": watch},
            {"kind": "sleep", "id": uid(4), "start": at(11, 3, 0), "end": at(11, 3, 15), "value": "awake", "source": watch},
            {"kind": "sleep", "id": uid(5), "start": at(11, 3, 15), "end": at(11, 7, 15), "value": "rem", "source": watch},
            # The iPhone's own guess overlaps the Watch's: it must not add to the time asleep.
            {"kind": "sleep", "id": uid(6), "start": at(11, 0, 0), "end": at(11, 7, 0), "value": "asleep", "source": phone},
            # A stray sample, deleted later.
            {"kind": "sleep", "id": uid(7), "start": at(11, 9, 0), "end": at(11, 11, 0), "value": "core", "source": watch},
            {"kind": "workout", "id": uid(8), "start": at(9, 18, 0), "end": at(9, 18, 40), "value": "37", "source": watch,
             "energy": 400.4, "distance": 6012.0},
        ])
        write(folder, "deleted.jsonl", [{"id": uid(7)}])
        write(folder, "hours.jsonl", [
            {"kind": "steps", "start": at(11, 8), "sum": 1000},
            {"kind": "steps", "start": at(11, 9), "sum": 500},
            # 09:00 again, later and larger: it replaces the first.
            {"kind": "steps", "start": at(11, 9), "sum": 800},
            # 23:00 on 12-10 belongs to 12-10.
            {"kind": "steps", "start": at(10, 23), "sum": 300},
            {"kind": "heart", "start": at(11, 8), "min": 55, "avg": 60, "max": 80},
            {"kind": "heart", "start": at(11, 9), "min": 58, "avg": 70, "max": 120},
            {"kind": "weight", "start": at(11, 7), "min": 70.2, "avg": 70.25, "max": 70.3},
            {"kind": "restingHeart", "start": at(11, 6), "avg": 52},
            {"kind": "hrv", "start": at(11, 3), "min": 30, "avg": 45, "max": 60},
            {"kind": "vo2max", "start": at(9, 18), "avg": 41.37},
            {"kind": "activeEnergy", "start": at(11, 8), "sum": 120.4},
            {"kind": "activeEnergy", "start": at(11, 9), "sum": 80},
            {"kind": "basalEnergy", "start": at(11, 8), "sum": 70},
            {"kind": "distance", "start": at(11, 8), "sum": 1500},
            {"kind": "distance", "start": at(11, 9), "sum": 750},
        ])
        write(folder, "samples.jsonl", [
            {"kind": "mindful", "id": uid(9), "start": at(11, 22, 0), "end": at(11, 22, 10), "value": "session", "source": phone},
            {"kind": "mindful", "id": uid(10), "start": at(11, 22, 5), "end": at(11, 22, 15), "value": "session", "source": watch},
        ])

        code, nights = run(folder, "sleep")
        expect("sleep answers", code == 0 and len(nights) == 1)
        night = nights[0]
        expect("the night is the morning it ends on", night["night"] == "2026-12-11")
        # Asleep: 23:45 to 03:00 and 03:15 to 07:15, plus the iPhone's 03:00 to 03:15 inside its own span = 7h30m.
        expect("overlapping sources count once (450 min)", night["asleep_min"] == 450)
        expect("in bed 480 min", night["in_bed_min"] == 480)
        expect("fell asleep 23:45, woke 07:15", night["fell_asleep"] == "23:45" and night["woke"] == "07:15")
        expect("stages from the Watch alone", night["stages_min"] == {"awake": 15, "core": 75, "deep": 120, "rem": 240})
        expect("a deleted sample is gone", night["woke"] != "11:00")

        code, steps = run(folder, "steps", "--days", "2")
        expect("steps per day, an hour sent again replaced", steps == [{"day": "2026-12-11", "steps": 1800},
                                                                       {"day": "2026-12-10", "steps": 300}])
        code, heart = run(folder, "heart")
        expect("heart low, average, high", heart == [{"day": "2026-12-11", "low": 55, "average": 65, "high": 120, "hours": 2,
                                                     "unit": "bpm"}])
        code, weight = run(folder, "weight")
        expect("weight in kg, one decimal", weight == [{"day": "2026-12-11", "low": 70.2, "average": 70.2, "high": 70.3,
                                                         "hours": 1, "unit": "kg"}])
        code, resting = run(folder, "resting-hr")
        expect("resting heart rate with no low or high", resting and resting[0]["low"] == 52 and resting[0]["high"] == 52)
        code, hrv = run(folder, "hrv")
        expect("hrv in ms", hrv and hrv[0]["average"] == 45 and hrv[0]["unit"] == "ms")
        code, vo2 = run(folder, "vo2max")
        expect("vo2max looks back 30 days", vo2 and vo2[0]["day"] == "2026-12-09" and vo2[0]["average"] == 41.4)
        code, kcal = run(folder, "energy")
        expect("energy adds active and basal", kcal == [{"day": "2026-12-11", "active_kcal": 200, "basal_kcal": 70,
                                                         "total_kcal": 270}])
        code, km = run(folder, "distance")
        expect("distance in km", km == [{"day": "2026-12-11", "km": 2.2}])
        code, calm = run(folder, "mindful")
        expect("mindful minutes count an overlap once", calm == [{"day": "2026-12-11", "minutes": 15, "sessions": 2}])
        code, none = run(folder, "flights")
        expect("a number with no data answers empty", code == 0 and none == [])
        code, work = run(folder, "workouts")
        expect("a workout with its name", work and work[0]["activity"] == "running" and work[0]["minutes"] == 40
               and work[0]["km"] == 6.01)
        code, state = run(folder, "status")
        expect("status counts", state["sleep"]["samples"] == 6 and state["steps"]["hours"] == 3
               and state["mindful"]["samples"] == 2 and state["weight"]["hours"] == 1 and "flights" not in state)

    if failures:
        print(f"{len(failures)} failed")
        return 1
    print("all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
