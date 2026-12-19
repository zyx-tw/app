#!/usr/bin/env python3
"""Checks kilo-bluetooth against a made-up phone: the jobs it queues, how it reads answers, and what it says while the
phone has not done a job (the app does Bluetooth only on screen).

A thread plays the zyx app (ZyxApp/BluetoothScan.swift) and kilod together, with made-up devices: it reads each new job
from jobs.jsonl, does it and appends the answer to done.jsonl.
"""

import json
import os
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
failed = 0

WATCH = "11111111-1111-4111-8111-111111111111"
BAND = "22222222-2222-4222-8222-222222222222"
TAG = "33333333-3333-4333-8333-333333333333"
GONE = "44444444-4444-4444-8444-444444444444"


def expect(what, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failed += 1


class Phone:
    def __init__(self, folder):
        self.folder = folder
        self.devices = [
            {"id": TAG, "rssi": -80, "connectable": False, "maker": 76},
            {"id": BAND, "name": "test: 手環", "rssi": -52, "connectable": True, "services": ["180F"], "battery": 64},
            {"id": WATCH, "name": "test: Sensor", "connected": True, "services": ["180A"]},
        ]
        self.levels = {BAND: 64}
        self.radio = None
        self.answering = True
        self.jobs = []
        self.seen = 0
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        while True:
            time.sleep(0.05)
            path = os.path.join(self.folder, "jobs.jsonl")
            if not os.path.exists(path):
                continue
            with open(path, encoding="utf-8") as f:
                jobs = [json.loads(line) for line in f]
            if not self.answering:
                continue
            for job in jobs[self.seen:]:
                self.jobs.append(job)
                with open(os.path.join(self.folder, "done.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps(self.do(job), ensure_ascii=False) + "\n")
            self.seen = len(jobs)

    def do(self, job):
        if self.radio:
            return {"job": job["id"], "ok": False, "error": self.radio}
        if job["op"] == "scan":
            devices = sorted(self.devices, key=lambda d: -(d.get("rssi") if d.get("rssi") is not None else -999))
            return {"job": job["id"], "ok": True, "devices": devices}
        out = []
        for i in job["devices"]:
            known = next((d for d in self.devices if d["id"] == i), None)
            if not known:
                out.append({"id": i, "error": "not_found"})
            elif i in self.levels:
                out.append({"id": i, "name": known.get("name"), "battery": self.levels[i]})
            else:
                out.append({"id": i, "name": known.get("name"), "error": "no_battery"})
        return {"job": job["id"], "ok": True, "devices": out}


def main():
    with tempfile.TemporaryDirectory() as tmp:
        state = os.path.join(tmp, "bluetooth")
        os.makedirs(state)
        env = dict(os.environ, KILO_BLUETOOTH_DIR=state, KILO_SOCKET=os.path.join(tmp, "none.sock"))
        phone = Phone(state)

        def cli(*args, wait=5):
            r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-bluetooth"), *args, "--wait", str(wait)],
                               capture_output=True, text=True, env=env)
            return r.returncode, r.stdout + r.stderr

        code, text = cli("scan")
        job = phone.jobs[-1]
        rows = text.splitlines()
        expect("scan listens 8 seconds by default", code == 0 and job["op"] == "scan" and job["seconds"] == 8
               and set(job) == {"id", "op", "seconds", "until"})
        expect("the strongest first, with signal, battery and id", rows[0].startswith(" -52 dBm  test: 手環")
               and "battery 64%" in rows[0] and rows[0].endswith(BAND))
        expect("a device with no name and its maker", "(no name)" in rows[1] and "Apple" in rows[1])
        expect("a connected device with no signal last", "connected" in rows[2] and rows[2].startswith("   - dBm"))
        code, text = cli("scan", "--seconds", "3", "--named")
        expect("seconds go to the phone, --named leaves the nameless out",
               phone.jobs[-1]["seconds"] == 3 and "(no name)" not in text and "test: 手環" in text)
        code, text = cli("scan", "--seconds", "30")
        expect("more than 20 seconds is refused before the phone", code != 0 and phone.jobs[-1]["seconds"] == 3)
        code, text = cli("scan", "--json")
        expect("json holds the devices", code == 0 and len(json.loads(text)["devices"]) == 3)

        code, text = cli("battery", BAND, WATCH, GONE.lower())
        job = phone.jobs[-1]
        expect("battery names the devices in order, upper case", job["devices"] == [BAND, WATCH, GONE]
               and set(job) == {"id", "op", "devices", "until"} and 590 < job["until"] - time.time() <= 600)
        expect("a level, a device without one, and one not found",
               code == 0 and "test: 手環: battery 64%" in text and "no_battery" in text and "not_found" in text)
        code, text = cli("battery", "not-an-id")
        expect("a word that is no id is refused before the phone", code != 0 and "not a device id" in text)
        code, text = cli("battery", BAND, BAND.lower())
        expect("one device twice is refused", code != 0 and "different device ids" in text)
        code, text = cli("battery", *[f"{n:08d}-0000-4000-8000-000000000000" for n in range(11)])
        expect("more than 10 devices is refused", code != 0)

        phone.radio = "off"
        code, text = cli("scan")
        expect("Bluetooth off is refused with why", code == 1 and "refused (off)" in text)
        phone.radio = "not_allowed"
        code, text = cli("battery", BAND)
        expect("not allowed says where to allow it", code == 1 and "Settings, Apps, Kilo, Bluetooth" in text)
        phone.radio = None

        phone.answering = False
        code, text = cli("scan", "--seconds", "2", wait=1)
        job_id = text.strip().rsplit(" ", 1)[-1]
        expect("no answer says to open Kilo, and how to read it later",
               code == 4 and "Kilo open on its screen" in text and "kilo-bluetooth result" in text and len(job_id) == 36)
        code, text = cli("jobs")
        expect("jobs shows it waits for the screen", "scan     waiting for Kilo on screen" in text)
        phone.answering = True
        code, text = cli("result", job_id)
        expect("result reads the answer once the app was opened", code == 0 and "test: 手環" in text)
        code, text = cli("result", "00000000-0000-4000-8000-000000000000")
        expect("result of an unknown job is refused", code != 0 and "no such job" in text)
        mode = os.stat(os.path.join(state, "jobs.jsonl")).st_mode & 0o777
        expect("the queue is the person's alone", mode == 0o600)

    print("all ok" if not failed else f"{failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
