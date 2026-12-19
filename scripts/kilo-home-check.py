#!/usr/bin/env python3
"""Checks kilo-home against a made-up phone: the jobs it queues, how it finds names in the newest list, what it says
for a home with no accessory, and what it says while the phone has not done a job (the app uses HomeKit only on
screen).

A thread plays the zyx app (ZyxApp/HomeBox.swift) and kilod together, with a made-up home: it reads each new job from
jobs.jsonl, does it and appends the answer to done.jsonl.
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

HOME = "11111111-1111-4111-8111-111111111111"
LAMP = "22222222-2222-4222-8222-222222222222"
POWER = "33333333-3333-4333-8333-333333333333"
LEVEL = "44444444-4444-4444-8444-444444444444"
SENSOR = "55555555-5555-4555-8555-555555555555"
HEAT = "66666666-6666-4666-8666-666666666666"
NIGHT = "77777777-7777-4777-8777-777777777777"
FAN = "88888888-8888-4888-8888-888888888888"
FAN_POWER = "99999999-9999-4999-8999-999999999999"


def expect(what, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failed += 1


def made_up_home():
    return {
        "id": HOME, "name": "test: 家", "primary": True, "rooms": ["test: 客廳", "test: 臥室"],
        "accessories": [
            {"id": LAMP, "name": "test: 檯燈", "room": "test: 客廳", "reachable": True, "category": "Lightbulb",
             "services": [{"name": "test: 檯燈", "kind": "lightbulb", "traits": [
                 {"id": POWER, "kind": "power", "value": False, "writable": True, "format": "bool"},
                 {"id": LEVEL, "kind": "brightness", "value": 80, "writable": True, "format": "int", "min": 0,
                  "max": 100, "step": 1, "unit": "percentage"}]}]},
            {"id": SENSOR, "name": "test: 溫度計", "room": "test: 臥室", "reachable": True, "category": "Sensor",
             "services": [{"name": "test: 溫度計", "kind": "temperature_sensor", "traits": [
                 {"id": HEAT, "kind": "current_temperature", "value": 23.5, "writable": False, "format": "float",
                  "unit": "celsius"}]}]},
            {"id": FAN, "name": "test: 電扇", "room": "test: 臥室", "reachable": False, "category": "Fan",
             "services": [{"name": "test: 電扇", "kind": "fan", "traits": [
                 {"id": FAN_POWER, "kind": "power", "writable": True, "format": "bool"}]}]},
        ],
        "scenes": [{"id": NIGHT, "name": "test: 晚安", "kind": "user"}],
    }


class Phone:
    def __init__(self, folder):
        self.folder = folder
        self.homes = [made_up_home()]
        self.refuse = None
        self.answering = True
        self.ran = []
        self.jobs = []
        self.seen = 0
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        while True:
            time.sleep(0.05)
            path = os.path.join(self.folder, "jobs.jsonl")
            if not os.path.exists(path) or not self.answering:
                continue
            with open(path, encoding="utf-8") as f:
                jobs = [json.loads(line) for line in f]
            for job in jobs[self.seen:]:
                self.jobs.append(job)
                with open(os.path.join(self.folder, "done.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps(self.do(job), ensure_ascii=False) + "\n")
            self.seen = len(jobs)

    def traits(self):
        return {t["id"]: (a, t) for h in self.homes for a in h["accessories"] for s in a["services"]
                for t in s["traits"]}

    def do(self, job):
        if self.refuse:
            return {"job": job["id"], "ok": False, "error": self.refuse}
        if job["op"] == "list":
            return {"job": job["id"], "ok": True, "homes": self.homes}
        if job["op"] == "scene":
            if job["scene"] not in [s["id"] for h in self.homes for s in h["scenes"]]:
                return {"job": job["id"], "ok": False, "error": "not_found"}
            self.ran.append(job["scene"])
            return {"job": job["id"], "ok": True}
        found = self.traits().get(job["characteristic"])
        if not found or found[0]["id"] != job["accessory"]:
            return {"job": job["id"], "ok": False, "error": "not_found"}
        accessory, trait = found
        if not accessory["reachable"]:
            return {"job": job["id"], "ok": False, "error": "unreachable"}
        value = job["value"]
        if trait["format"] == "bool" and not isinstance(value, bool):
            return {"job": job["id"], "ok": False, "error": "bad_value"}
        if trait["format"] == "int" and (isinstance(value, bool) or not trait["min"] <= value <= trait["max"]):
            return {"job": job["id"], "ok": False, "error": "bad_value"}
        trait["value"] = value
        return {"job": job["id"], "ok": True, "value": value}


def main():
    with tempfile.TemporaryDirectory() as tmp:
        state = os.path.join(tmp, "homekit")
        os.makedirs(state)
        env = dict(os.environ, KILO_HOME_DIR=state, KILO_SOCKET=os.path.join(tmp, "none.sock"))
        phone = Phone(state)

        def cli(*args, wait=5):
            r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-home"), *args, "--wait", str(wait)],
                               capture_output=True, text=True, env=env)
            return r.returncode, r.stdout + r.stderr

        # A home with no accessory, and no home at all, are answers, not errors.
        phone.homes = []
        code, text = cli("list")
        expect("no home says so, exit 0", code == 0 and "no home" in text)
        code, text = cli("on", "檯燈")
        expect("switching with no accessory says there is none", code != 0 and "no accessories in the person's home" in text)
        empty = made_up_home()
        empty["accessories"], empty["scenes"] = [], []
        phone.homes = [empty]
        code, text = cli("list")
        expect("a home with no accessory says so, exit 0",
               code == 0 and "no accessories: this home has none yet" in text and "scenes: none" in text)
        code, text = cli("scene", "晚安")
        expect("a scene in a home with none says there is none", code != 0 and "no scenes in the person's home" in text)

        phone.homes = [made_up_home()]
        code, text = cli("list")
        job = phone.jobs[-1]
        expect("list queues only its own, for 10 minutes", job["op"] == "list" and set(job) == {"id", "op", "until"}
               and 590 < job["until"] - time.time() <= 600)
        expect("list shows rooms, states and units", code == 0 and "test: 客廳 / test: 檯燈" in text
               and "power off, brightness 80%" in text and "current_temperature 23.5°C (read only)" in text)
        expect("an accessory not reachable says so, with no value", "not reachable" in text and "power ?" in text)
        expect("scenes are listed", "scenes: test: 晚安" in text)
        code, text = cli("list", "--json")
        expect("json holds the homes", code == 0 and json.loads(text)["homes"][0]["id"] == HOME)

        code, text = cli("on", "檯燈")
        job = phone.jobs[-1]
        expect("on finds the lamp by part of its name and writes its power",
               code == 0 and job["op"] == "set" and job["accessory"] == LAMP and job["characteristic"] == POWER
               and job["value"] is True and 110 < job["until"] - time.time() <= 120)
        expect("on says what it did", "test: 檯燈: power set to on, now on" in text)
        code, text = cli("set", "TEST: 檯燈", "brightness", "40")
        job = phone.jobs[-1]
        expect("set by name in any case and kind, a number", code == 0 and job["characteristic"] == LEVEL
               and job["value"] == 40 and "brightness set to 40" in text)
        code, text = cli("set", LAMP.lower(), LEVEL, "150")
        expect("a value out of range is refused with why", code == 1 and "refused (bad_value)" in text)
        code, text = cli("set", "溫度計", "current_temperature", "20")
        expect("a read-only characteristic is refused before the phone", code != 0 and "can only be read" in text)
        code, text = cli("set", "檯燈", "hue", "20")
        expect("a kind the accessory lacks names what it takes", code != 0 and "brightness, power" in text)
        code, text = cli("off", "電扇")
        expect("an accessory that does not answer is refused with why", code == 1 and "unreachable" in text)
        code, text = cli("on", "test")
        expect("a name that matches several asks for one", code != 0 and "3 accessories match 'test'" in text)
        code, text = cli("on", "冰箱")
        expect("an unknown name says to list again", code != 0 and "kilo-home list" in text)

        code, text = cli("scene", "晚安")
        expect("scene runs it by name", code == 0 and phone.ran == [NIGHT] and "ran the scene test: 晚安" in text
               and set(phone.jobs[-1]) == {"id", "op", "scene", "until"})

        phone.refuse = "not_allowed"
        code, text = cli("list")
        expect("not allowed says where to allow it", code == 1 and "Settings, Apps, Kilo, Home Data" in text)
        phone.refuse = None

        phone.answering = False
        code, text = cli("scene", "晚安", wait=1)
        job_id = text.strip().rsplit(" ", 1)[-1]
        expect("no answer says to open Kilo, 2 minutes for a scene, and how to read it later",
               code == 4 and "Kilo open on its screen" in text and "waits 2 minutes" in text and len(job_id) == 36)
        code, text = cli("jobs")
        expect("jobs shows it waits for the screen", "scene  waiting for Kilo on screen" in text)
        phone.answering = True
        code, text = cli("result", job_id)
        expect("result reads the answer once the app was opened", code == 0 and "scene done" in text)
        code, text = cli("result", "00000000-0000-4000-8000-000000000000")
        expect("result of an unknown job is refused", code != 0 and "no such job" in text)
        mode = os.stat(os.path.join(state, "jobs.jsonl")).st_mode & 0o777
        expect("the queue is the person's alone", mode == 0o600)

    print("all ok" if not failed else f"{failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
