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
        bin_dir = os.path.join(tmp, "bin")
        os.makedirs(bin_dir)
        report = {"SPBluetoothDataType": [{"device_connected": [
            {"test: 滑鼠": {"device_minorType": "Mouse", "device_batteryLevelMain": "81%"}},
            {"test: 喇叭": {"device_minorType": "Speaker"}}],
            "device_not_connected": [
            {"test: 耳機": {"device_minorType": "Headphones", "device_batteryLevelLeft": "67%",
                           "device_batteryLevelRight": "64 %", "device_batteryLevelCase": "100%"}},
            {"test: 舊鍵盤": {"device_minorType": "Keyboard"}}]}]}
        with open(os.path.join(tmp, "report.json"), "w") as f:
            json.dump(report, f)
        fake_ssh = os.path.join(bin_dir, "ssh")
        with open(fake_ssh, "w") as f:
            f.write("#!/bin/sh\necho \"$@\" > \"$FAKE_SSH_ARGS\"\n"
                    "[ -n \"$FAKE_SSH_FAIL\" ] && exit 255\ncat \"$FAKE_SSH_REPORT\"\n")
        os.chmod(fake_ssh, 0o755)
        env.update(PATH=bin_dir + os.pathsep + env["PATH"], KILO_BLUETOOTH_MAC="test-mac",
                   FAKE_SSH_REPORT=os.path.join(tmp, "report.json"), FAKE_SSH_ARGS=os.path.join(tmp, "ssh-args"))
        jobs_before = len(phone.jobs)
        code, text = cli("battery")
        with open(os.path.join(tmp, "ssh-args")) as f:
            sent = f.read()
        rows = text.splitlines()
        expect("battery with no device asks the Mac, not the phone",
               code == 0 and len(phone.jobs) == jobs_before and "test-mac system_profiler SPBluetoothDataType -json" in sent
               and "BatchMode=yes" in sent)
        expect("a connected device first, then AirPods left, right and case, marked as last heard",
               len(rows) == 2 and rows[0] == "test: 滑鼠: battery 81% (connected to the Mac)"
               and rows[1].startswith("test: 耳機: left 67%, right 64%, case 100% (not connected"))
        code, text = cli("battery", "--json")
        found = json.loads(text)["devices"]
        expect("json holds the levels as numbers", code == 0 and found[1]["left"] == 67 and found[1]["case"] == 100
               and found[0]["connected"] is True and found[1]["connected"] is False)
        env["FAKE_SSH_FAIL"] = "1"
        code, text = cli("battery")
        expect("a Mac out of reach is refused with why", code == 1 and "refused (mac)" in text and "test-mac" in text)
        del env["FAKE_SSH_FAIL"]

        mode = os.stat(os.path.join(state, "jobs.jsonl")).st_mode & 0o777
        expect("the queue is the person's alone", mode == 0o600)

    print("all ok" if not failed else f"{failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
