#!/usr/bin/env python3
"""Checks kilo-health against made-up data: overlapping sources, a night across midnight, an hour sent again,
a deleted sample, and no data at all; then the nudges against a fake kilod socket and a fake satchel, and the
Monday dinner against a fake portal and a fake model."""

import datetime as dt
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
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


def nudges(expect):
    """The 4 nudges on made-up data: when each speaks, that a quiet one sends nothing, that --dry-run keeps no
    state, and that the words go to home as notify_home from health."""
    work = tempfile.mkdtemp()
    sock, heard = os.path.join(work, "kilo.sock"), []

    def serve():
        server = socket.socket(socket.AF_UNIX)
        server.bind(sock)
        server.listen(8)
        while True:
            conn, _ = server.accept()
            heard.append(json.loads(conn.makefile().readline()))
            conn.sendall(b'{"ok": true}\n')
            conn.close()

    threading.Thread(target=serve, daemon=True).start()
    while not os.path.exists(sock):
        time.sleep(0.01)
    data, state = os.path.join(work, "health"), os.path.join(work, "state.json")
    satchel = os.path.join(work, "satchel")
    calendar = os.path.join(work, "calendar.json")
    with open(satchel, "w") as f:
        f.write(f"#!/bin/sh\ncat {calendar}\n")
    os.chmod(satchel, 0o755)
    os.makedirs(data)
    env = dict(os.environ, KILO_HEALTH_DIR=data, KILO_HEALTH_TZ="Asia/Taipei", KILO_SOCKET=sock,
               KILO_HEALTH_NUDGE_STATE=state, KILO_SATCHEL=satchel)

    def nudge(kind, now, *more):
        n = len(heard)
        p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-health"), "nudge", kind, "--now", now, *more],
                           env=env, capture_output=True, text=True)
        return p.returncode, p.stdout.strip(), heard[n:]

    def day(month, d, hour=0):
        return dt.datetime(2026, month, d, hour, tzinfo=TZ).timestamp()

    def worn_day(month, d, resting, hrv, night=True):
        """A day of Watch data: heart every hour (or 3 afternoon hours only), a resting rate and an HRV."""
        hours = range(24) if night else (14, 15, 16)
        write(data, "hours.jsonl", [{"kind": "heart", "start": day(month, d, h), "min": 55, "avg": 70, "max": 90} for h in hours]
              + [{"kind": "restingHeart", "start": day(month, d, 6), "avg": resting},
                 {"kind": "hrv", "start": day(month, d, 3), "min": hrv, "avg": hrv, "max": hrv}])

    # Bedtime: tomorrow morning's first event, in Taipei time; all-day, cancelled and afternoon ones do not count.
    def events(rows, errors=()):
        with open(calendar, "w") as f:
            json.dump({"events": rows, "errors": list(errors)}, f)

    events([{"title": "Holiday", "start": "2026-12-12T16:00:00Z", "allDay": True},
            {"title": "Cancelled", "start": "2026-12-12T23:00:00Z", "allDay": False, "status": "cancelled"},
            {"title": "Afternoon", "start": "2026-12-13T06:00:00Z", "allDay": False}])
    code, out, told = nudge("bedtime", "2026-12-12T23:00")
    expect("bedtime: nothing tomorrow morning says nothing", code == 0 and out == "" and told == [])
    events([{"title": "Standup", "start": "2026-12-13T01:00:00Z", "allDay": False},
            {"title": "Early", "start": "2026-12-13T00:10:00Z", "allDay": False}])
    code, out, told = nudge("bedtime", "2026-12-12T23:00", "--dry-run")
    expect("bedtime: the earliest of tomorrow morning, in Taipei time", "08:10" in out and "Early" in out and "2 個" in out)
    expect("bedtime: --dry-run sends nothing and keeps no state", told == [] and not os.path.exists(state))
    code, out, told = nudge("bedtime", "2026-12-12T23:00")
    expect("bedtime: told to home as notify_home from health", len(told) == 1 and told[0]["from"] == "health"
           and "Early" in told[0]["notify_home"] and "23:45" in told[0]["notify_home"])
    expect("bedtime: nothing of the data on stdout", "Early" not in out and "08:10" not in out)
    events([], errors=[{"account": "icloud", "error": "401"}])
    code, out, told = nudge("bedtime", "2026-12-12T23:00")
    expect("bedtime: a calendar not read fails, and says nothing", code != 0 and told == [])

    # Watch: steps today and no heart rate. Heart data last came on 12-10.
    os.remove(state)
    for d in range(1, 11):
        worn_day(12, d, 62, 45)
    for d in (11, 12, 13, 14, 15, 16):
        write(data, "hours.jsonl", [{"kind": "steps", "start": day(12, d, 8), "sum": 900}])
    code, out, told = nudge("watch", "2026-12-12T10:00", "--dry-run")
    expect("watch: off 2 days, said with the last time", "12/10 23:00" in out and "2 天" in out and told == [])
    expect("watch: --dry-run keeps no state", not os.path.exists(state))
    code, out, told = nudge("watch", "2026-12-12T10:00")
    expect("watch: sent", len(told) == 1)
    code, out, told = nudge("watch", "2026-12-12T10:30")
    expect("watch: once a day", told == [])
    sent = [len(nudge("watch", f"2026-12-{d}T10:00")[2]) for d in (13, 14, 15)]
    expect("watch: stops after 3 reminders with no change", sent == [1, 1, 0])
    write(data, "hours.jsonl", [{"kind": "heart", "start": day(12, 15, 20), "min": 60, "avg": 70, "max": 80}])
    code, out, told = nudge("watch", "2026-12-16T10:00")
    expect("watch: Watch data came back, so it may remind again", len(told) == 1)
    code, out, told = nudge("watch", "2026-12-17T10:00")
    expect("watch: no steps today either (no sync) says nothing", told == [] and out == "")
    write(data, "hours.jsonl", [{"kind": "steps", "start": day(12, 18, 8), "sum": 900},
                                {"kind": "heart", "start": day(12, 18, 8), "min": 60, "avg": 70, "max": 80}])
    code, out, told = nudge("watch", "2026-12-18T10:00")
    expect("watch: worn today says nothing", told == [] and out == "")

    # Alert: 30 days near 62 bpm and 45 ms, then 2 days at 70 and 30 ms.
    data2 = os.path.join(work, "health2")
    os.makedirs(data2)
    env["KILO_HEALTH_DIR"], data = data2, data2
    os.remove(state)
    for d in range(1, 30):
        worn_day(11, d, 61 + d % 3, 44 + d % 3)
    worn_day(11, 30, 70, 30)
    code, out, told = nudge("alert", "2026-11-30T21:00", "--dry-run")
    expect("alert: 1 high day is not enough", out == "")
    worn_day(12, 1, 71, 31)
    code, out, told = nudge("alert", "2026-12-01T21:00", "--dry-run")
    expect("alert: 2 high days and HRV down", "70" in out and "71" in out and "62" in out and "ms" in out)
    code, out, told = nudge("alert", "2026-12-01T21:00")
    expect("alert: sent once", len(told) == 1)
    worn_day(12, 2, 72, 30)
    code, out, told = nudge("alert", "2026-12-02T21:00")
    expect("alert: not again within 3 days", told == [])
    # A day worn 3 afternoon hours reads high: it does not count.
    data3 = os.path.join(work, "health3")
    os.makedirs(data3)
    env["KILO_HEALTH_DIR"], data = data3, data3
    os.remove(state)
    for d in range(1, 30):
        worn_day(11, d, 62, 45)
    worn_day(11, 30, 86, 30, night=False)
    worn_day(12, 1, 91, 30, night=False)
    code, out, told = nudge("alert", "2026-12-01T21:00", "--dry-run")
    expect("alert: days worn only a few hours are skipped", out == "")
    worn_day(12, 2, 62, 46)
    worn_day(12, 3, 63, 44)
    code, out, told = nudge("alert", "2026-12-03T21:00", "--dry-run")
    expect("alert: normal days say nothing", out == "")

    # Week: steps up a third, resting rate the same, sleep missing the week before.
    data4 = os.path.join(work, "health4")
    os.makedirs(data4)
    env["KILO_HEALTH_DIR"], data = data4, data4
    for d in range(1, 14):
        write(data, "hours.jsonl", [{"kind": "steps", "start": day(12, d, 9), "sum": 12000 if d >= 6 else 9000}])
    code, out, told = nudge("week", "2026-12-13T20:00", "--dry-run")
    expect("week: names the number that moved", "12,000" in out and "33%" in out and "12/6 到 12/12" in out)
    expect("week: says what the Watch did not record", "睡眠" in out and "0 晚" in out)
    expect("week: today's half day is left out", "12/13" not in out)


def bento(expect):
    """The Monday dinner: a fake portal with one closed order holding the person's line, a fake model that counts
    its calls. Before dinner and on a day without an order nothing is written; a run again adds nothing."""
    import http.server
    me, other = uid(41), uid(42)
    orders = [{"id": uid(51), "date": "2026-12-14", "status": "closed", "batch": None, "restaurant": "Made-up Rice"},
              {"id": uid(52), "date": "2026-12-07", "status": "closed", "batch": None, "restaurant": "Old Rice"}]
    full = {uid(51): {"restaurant": {"name": "Made-up Rice"}, "lines": [
                {"userId": other, "name": "beef", "options": [], "price": 140},
                {"userId": me, "name": "pork", "options": [{"group": "rice", "label": "purple rice"},
                                                           {"group": "add", "label": "egg"}], "price": 140}]},
            uid(52): {"restaurant": {"name": "Old Rice"}, "lines": [{"userId": other, "name": "x", "options": [], "price": 1}]}}

    class Portal(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])) or "{}")
            tool = self.path.rsplit("/", 1)[-1]
            ok = self.headers.get("Authorization") == "Bearer made-up-key"
            out = ({"error": "no key"} if not ok else {"id": me} if tool == "whoami" else
                   {"orders": orders} if tool == "list_bento_orders" else full[body["orderId"]])
            data = json.dumps(out).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *a):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Portal)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    work = tempfile.mkdtemp()
    calls = os.path.join(work, "calls")
    fake = os.path.join(work, "claude")
    with open(fake, "w") as f:
        f.write(f"#!/bin/sh\necho x >> {calls}\n"
                'echo \'{"structured_output": {"kcal": 712.4, "protein": 31, "carbs": 88.6, "fat": 24}}\'\n')
    os.chmod(fake, 0o755)
    data = os.path.join(work, "health")
    env = dict(os.environ, KILO_HEALTH_DIR=data, KILO_HEALTH_TZ="Asia/Taipei", KILO_SOCKET=os.path.join(work, "none"),
               KILO_HEALTH_PORTAL=f"http://127.0.0.1:{server.server_port}", KILO_HEALTH_PORTAL_KEY="made-up-key",
               KILO_HEALTH_CLAUDE=fake)

    def go(now):
        p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-health"), "bento", "--now", now],
                           env=env, capture_output=True, text=True)
        return p.returncode, p.stdout + p.stderr

    def jobs():
        try:
            with open(os.path.join(data, "meals.jsonl")) as f:
                return [json.loads(x) for x in f]
        except FileNotFoundError:
            return []

    code, out = go("2026-12-14T12:00")
    expect("bento: before dinner nothing is written", code == 0 and not jobs() and not out)
    code, out = go("2026-12-08T19:00")
    expect("bento: a day without the person's line writes nothing", code == 0 and not jobs() and not out)
    code, out = go("2026-12-14T19:00")
    job = (jobs() or [{}])[0]
    expect("bento: the person's line is queued as bento-<date> (exit 0 or 4)", code in (0, 4) and len(jobs()) == 1
           and job.get("id") == "bento-2026-12-14")
    expect("bento: the name holds the place, the dish, the options and says estimate",
           job.get("name") == "Made-up Rice pork(purple rice、egg) (估計)")
    expect("bento: eaten at 18:30 that day, with the estimate", job.get("time") == at(14, 18, 30)
           and job.get("nutrients") == {"energy": 712, "protein": 31, "carbs": 89, "fat": 24})
    code, out = go("2026-12-15T09:00")
    expect("bento: a late run the next day adds nothing and asks no model again",
           code == 0 and len(jobs()) == 1 and open(calls).read().count("x") == 1 and "already" in out)
    env["KILO_HEALTH_PORTAL_KEY"] = "wrong"
    code, out = go("2026-12-14T19:00")
    expect("bento: a portal error fails loudly", code != 0 and "no key" in out)
    server.shutdown()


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

    with tempfile.TemporaryDirectory() as folder:
        env = dict(os.environ, KILO_HEALTH_DIR=folder, KILO_HEALTH_TZ="Asia/Taipei",
                   KILO_SOCKET=os.path.join(folder, "no-kilod.sock"))

        def meal(*args):
            p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-health"), "meal", *args, "--wait", "0"],
                               env=env, capture_output=True, text=True)
            return p.returncode, p.stdout + p.stderr

        def jobs():
            with open(os.path.join(folder, "meals.jsonl")) as f:
                return [json.loads(line) for line in f]

        lunch = ("add", "2026-12-11-lunch", "--name", "made-up noodles", "--at", "2026-12-11 12:30", "--kcal", "650",
                 "--protein", "30", "--sodium", "2400")
        code, out = meal(*lunch)
        expect("a meal is queued until the phone answers (exit 4)", code == 4 and "queued" in out)
        expect("the job holds the meal", jobs() == [{"id": "2026-12-11-lunch", "version": 1, "remove": False,
                                                    "name": "made-up noodles", "time": at(11, 12, 30),
                                                    "nutrients": {"energy": 650, "protein": 30, "sodium": 2400}}])
        meal(*lunch)
        expect("the same meal again adds no job", len(jobs()) == 1)
        write(folder, "meals-done.jsonl", [{"id": "2026-12-11-lunch", "version": 1, "written": True}])
        code, out = meal(*lunch)
        expect("a meal the phone wrote says written (exit 0)", code == 0 and "written" in out)
        code, _ = meal(*lunch[:-2], "--sodium", "1200")
        expect("a correction is the next version", code == 4 and jobs()[-1]["version"] == 2
               and jobs()[-1]["nutrients"]["sodium"] == 1200)
        write(folder, "meals-done.jsonl", [{"id": "2026-12-11-lunch", "version": 2, "written": False, "error": "Not authorized"}])
        code, out = meal(*lunch[:-2], "--sodium", "1200")
        expect("a refused meal says why (exit 1)", code == 1 and "Not authorized" in out)
        code, _ = meal("remove", "2026-12-11-lunch")
        expect("a remove is the next version", code == 4 and jobs()[-1] == {"id": "2026-12-11-lunch", "version": 3, "remove": True})
        code, _ = meal("remove", "never-logged")
        expect("removing an unknown meal is refused", code == 2)
        code, _ = meal("add", "bad id", "--name", "x", "--kcal", "1")
        expect("an id with a space is refused", code == 2)
        code, _ = meal("add", "dinner", "--name", "x", "--kcal", "20000")
        expect("energy past one meal is refused", code == 2)
        code, _ = meal("add", "dinner", "--name", "x", "--protein", "20")
        expect("a meal without energy is refused", code == 2)
        code, listed = run(folder, "meals")
        expect("meals lists each meal once, as its newest job", code == 0 and listed == [
            {"id": "2026-12-11-lunch", "version": 3, "state": "queued"}])

        source = "tw.zyx.app"
        write(folder, "samples.jsonl", [
            {"kind": "food", "id": uid(31), "start": at(11, 12, 30), "end": at(11, 12, 30), "value": "made-up noodles",
             "source": source, "nutrients": {"energy": 650, "protein": 30}, "meal": "2026-12-11-lunch"},
            {"kind": "food", "id": uid(32), "start": at(11, 19, 0), "end": at(11, 19, 0), "value": "made-up rice",
             "source": source, "nutrients": {"energy": 500.5, "protein": 12}},
            {"kind": "food", "id": uid(33), "start": at(11, 21, 0), "end": at(11, 21, 0), "value": "deleted snack",
             "source": source, "nutrients": {"energy": 200}},
        ])
        write(folder, "deleted.jsonl", [{"id": uid(33)}])
        code, food = run(folder, "nutrition")
        expect("nutrition totals a day's food entries", code == 0 and food and food[0]["total"] == {"kcal": 1150.5, "protein_g": 42})
        expect("nutrition lists each entry in time order, without the deleted one",
               food and [e["name"] for e in food[0]["entries"]] == ["made-up noodles", "made-up rice"]
               and food[0]["entries"][0]["kilo_id"] == "2026-12-11-lunch")
    nudges(expect)
    bento(expect)

    if failures:
        print(f"{len(failures)} failed")
        return 1
    print("all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
