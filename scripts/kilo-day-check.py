#!/usr/bin/env python3
"""Checks kilo-day against made-up ledgers: Health (sleep across midnight, a workout, a meal, steps), visits with a
named place and travel between, how the person moved (a ride inside that travel, a walk outside it), a Uber order, 2 transcripts (the person's words in a tab, Kilo's own work, and a
`claude -p` that is no tab), with calendar, finance and GitHub offline. Unknown time must show; the week must add up."""

import datetime as dt
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
TZ = ZoneInfo("Asia/Taipei")
DAY = dt.date(2026, 12, 11)


def at(day, hour, minute=0):
    return dt.datetime(2026, 12, day, hour, minute, tzinfo=TZ).timestamp()


def iso(t):
    return dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def uid(n):
    return f"00000000-0000-4000-8000-{n:012d}"


def write(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "a") as f:
        for r in rows:
            # Compact, as Claude Code writes its transcripts.
            f.write(json.dumps(r, ensure_ascii=False, separators=(",", ":")) + "\n")


def main():
    failures = []

    def expect(what, ok):
        print(("ok   " if ok else "FAIL ") + what)
        if not ok:
            failures.append(what)

    with tempfile.TemporaryDirectory() as root:
        health, places, state, cache, motion = (os.path.join(root, n) for n in ("health", "location", "state", "cache", "motion"))
        home = "11111111-1111-4111-8111-111111111111"
        old_home = "44444444-4444-4444-8444-444444444444"
        tab = "22222222-2222-4222-8222-222222222222"
        script = "33333333-3333-4333-8333-333333333333"
        os.makedirs(state)
        json.dump({"id": home, "past": [old_home]}, open(os.path.join(state, "home.json"), "w"))
        watch = "com.apple.health.WATCH"
        write(os.path.join(health, "samples.jsonl"), [
            {"kind": "sleep", "id": uid(1), "start": at(10, 23, 30), "end": at(11, 3), "value": "core", "source": watch},
            {"kind": "sleep", "id": uid(2), "start": at(11, 3, 10), "end": at(11, 7), "value": "deep", "source": watch},
            {"kind": "workout", "id": uid(3), "start": at(11, 18), "end": at(11, 18, 40), "value": "37", "source": watch, "energy": 300},
            {"kind": "food", "id": uid(4), "start": at(11, 12, 30), "end": at(11, 12, 30), "value": "made-up noodles",
             "source": "tw.zyx.app", "nutrients": {"energy": 650}, "meal": "lunch"},
        ])
        write(os.path.join(health, "hours.jsonl"), [{"kind": "steps", "start": at(11, 8), "sum": 1200}])
        # Open sea, made up: the lab, and a spot 2 km away.
        write(os.path.join(places, "visits.jsonl"), [
            {"id": uid(11), "arrival": at(11, 9), "departure": at(11, 12), "lat": 23.0, "lon": 123.0, "accuracy": 30},
            {"id": uid(12), "arrival": at(11, 12, 20), "departure": at(11, 13, 30), "lat": 23.0, "lon": 123.02, "accuracy": 30},
        ])
        # Made up: a walk to a car, a ride (stopped at a light: automotive and stationary), a walk, then still; later
        # a walk on its own, and a 1-minute step that is too short to tell.
        write(os.path.join(motion, "motion.jsonl"), [
            {"start": at(11, 11, 0), "kinds": ["stationary"], "confidence": 2},
            {"start": at(11, 12, 2), "kinds": ["walking"], "confidence": 2},
            {"start": at(11, 12, 5), "kinds": ["automotive", "stationary"], "confidence": 2},
            {"start": at(11, 12, 15), "kinds": ["walking"], "confidence": 2},
            {"start": at(11, 12, 19), "kinds": ["stationary"], "confidence": 2},
            {"start": at(11, 16, 30), "kinds": ["walking"], "confidence": 1},
            {"start": at(11, 16, 45), "kinds": ["stationary"], "confidence": 2},
            {"start": at(11, 17, 0), "kinds": ["walking"], "confidence": 2},
            {"start": at(11, 17, 1), "kinds": ["stationary"], "confidence": 2},
        ])
        json.dump([{"name": "實驗室", "lat": 23.0, "lon": 123.0, "radius": 100}], open(os.path.join(places, "places.json"), "w"))
        # The Mac, made up: an editor on a known repo, a paper in a browser, mail, a pass through Finder, and Kilo.
        mac = [("Xcode", "com.apple.dt.Xcode", "made-up-repo — Focus.swift", at(11, 14, 2), at(11, 14, 20)),
               ("Xcode", "com.apple.dt.Xcode", "made-up-repo — Store.swift", at(11, 14, 21), at(11, 14, 40)),
               ("Safari", "com.apple.Safari", "A made-up paper - arXiv", at(11, 15, 0), at(11, 15, 30)),
               ("Mail", "com.apple.mail", "Inbox", at(11, 15, 30), at(11, 15, 45)),
               ("Finder", "com.apple.finder", None, at(11, 15, 45), at(11, 15, 46)),
               ("Safari", "com.apple.Safari", "A made-up shop", at(11, 16, 10), at(11, 16, 25)),
               ("Kilo", "tw.zyx.app", "Kilo", at(11, 19, 0), at(11, 19, 20))]
        write(os.path.join(state, "focus", "focus.jsonl"),
              [{"app": a, "bundle": b, "title": t, "start": s, "end": e} for a, b, t, s, e in mac])
        os.makedirs(cache)
        json.dump(["made-up-repo"], open(os.path.join(cache, "repos.json"), "w"))
        db = os.path.join(root, "ubereats.db")
        c = sqlite3.connect(db)
        c.execute("create table orders (kind text, store text, placed_at text, charged_at text, total integer, cancelled integer)")
        c.execute("insert into orders values ('eats', 'made-up bento', '2026-12-11T19:30:00+08:00', null, 18000, 0)")
        c.commit()
        c.close()
        projects = os.path.join(root, "claude", "projects", "-tmp-repo")

        def record(session, t, words=None, cli=True, internal=False):
            r = {"type": "user" if words else "assistant", "timestamp": iso(t), "sessionId": session, "cwd": "/nonexistent/repo",
                 "entrypoint": "cli" if cli else "sdk-cli", "message": {"content": words or "working"}}
            if words:
                r.update(turnOrigin="human" if cli else "sdk", promptId="p", turnPromptId="p")
                if internal:
                    r["message"]["content"] = '<kilo-internal from="home">' + words
            return r

        write(os.path.join(projects, tab + ".jsonl"),
              [{"type": "ai-title", "aiTitle": "made-up refactor", "sessionId": tab}]
              + [record(tab, at(11, 14, 0), "please refactor")]
              + [record(tab, at(11, 14, m)) for m in range(1, 50, 3)]
              + [record(tab, at(11, 15, 5), "hello", internal=True)])
        write(os.path.join(projects, home + ".jsonl"), [record(home, at(11, 21, m), "hi" if m == 0 else None) for m in range(0, 10, 2)])
        summary = record(tab, at(11, 16, 0), "a long summary of the conversation so far")
        summary["isCompactSummary"] = True
        write(os.path.join(projects, tab + ".jsonl"), [summary])
        write(os.path.join(projects, old_home + ".jsonl"), [record(old_home, at(11, 8, 0), "morning")])
        write(os.path.join(projects, script + ".jsonl"), [record(script, at(11, 22, 0), "a script's prompt", cli=False)])

        golem_ledger = os.path.join(root, "golem.jsonl")
        write(golem_ledger, [{"ts": int(at(11, 10, 30) * 1000), "kind": "deploy.live", "repo": "zyx-tw/golem", "version": "sha-abc1234"},
                             {"ts": int(at(11, 16, 30) * 1000), "kind": "incident.opened", "project": "made-up.zyx.tw", "title": "HTTP 502"},
                             {"ts": int(at(11, 16, 30) * 1000) - 86400_000, "kind": "deploy.live", "repo": "zyx-tw/yesterday"}])
        env = dict(os.environ, KILO_DAY_GOLEM=golem_ledger, KILO_HEALTH_DIR=health, KILO_PLACES_DIR=places, KILO_MOTION_DIR=motion, STATE_DIRECTORY=state, KILO_DAY_CACHE=cache,
                   KILO_DAY_TRANSCRIPTS=os.path.join(root, "claude", "projects", "*", "*.jsonl"), KILO_DAY_UBEREATS=db,
                   KILO_DAY_OFFLINE="1", KILO_HEALTH_TZ="Asia/Taipei", KILO_PLACES_TZ="Asia/Taipei", KILO_DAY_TZ="Asia/Taipei",
                   PATH="/nonexistent")

        def run(*args, now=None):
            p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-day"), *args, "--json"],
                               env=dict(env, KILO_DAY_NOW=str(now or at(13, 0))),
                               capture_output=True, text=True)
            if p.returncode:
                print(p.stderr)
            return json.loads(p.stdout)

        out = run(DAY.isoformat())
        line = [(i["start"], i.get("end"), i["kind"]) for i in out["timeline"]]
        whats = [i["what"] for i in out["timeline"]]
        expect("sleep across midnight starts the day, the 10-minute wake inside it merged",
               ("00:00", "07:00", "sleep") in line)
        expect("a visit at a named place", ("09:00", "12:00", "place") in line and "在 實驗室" in whats)
        expect("travel between 2 places", ("12:00", "12:20", "travel") in line)
        expect("the travel between 2 places says how it went, and its motion is not a line of its own",
               "移動：實驗室 到 沒命名的地方(走路 3 分、搭車 10 分、走路 4 分)" in whats
               and not any(i["kind"] == "walk" and "12:00" <= i["start"] < "12:20" for i in out["timeline"]))
        expect("a walk outside any trip is a line, a 1-minute one is not",
               ("16:30", "16:45", "walk") in line and not any(i["start"] == "17:00" for i in out["timeline"]))
        expect("still fills no time", ("13:30", "14:00", "unknown") in line and out["sources"]["motion"] == "ok")
        expect("an unnamed place says so", "在 沒命名的地方" in whats)
        expect("the meal, the workout and the Uber order are on the line",
               ("12:30", None, "meal") in line and ("18:00", "18:40", "exercise") in line
               and any("Uber Eats：made-up bento NT$180" == w for w in whats))
        expect("the person's words in a tab are their work", ("14:00", "14:01", "work") in line)
        expect("Kilo's own work is one line an hour", any(i["kind"] == "kilo" and "made-up refactor" in i["what"] for i in out["timeline"]))
        expect("a kilo-internal message is not the person's", not any(i["kind"] == "work" and i["start"] == "15:05" for i in out["timeline"]))
        expect("home is a chat with Kilo", ("21:00", "21:01", "chat") in line)
        expect("a compact summary is not the person's words", not any(i["start"] == "16:00" and i["kind"] == "work" for i in out["timeline"]))
        expect("an earlier home conversation is home too", ("08:00", "08:01", "chat") in line)
        expect("a script's prompt is not the person's", not any(i["start"] == "22:00" for i in out["timeline"]))
        expect("time no source covers is unknown", ("07:00", "08:00", "unknown") in line and ("13:30", "14:00", "unknown") in line)
        expect("an editor's window is development on the repo it names",
               any(i["kind"] == "computer" and i["start"] == "14:02" and i["end"] == "14:40" and "開發 made-up-repo" in i["what"]
                   for i in out["timeline"]))
        expect("a paper in a browser is research, mail is communication, any other page is browsing",
               ("15:00", "15:30", "computer") in line and any("電腦：研究" in w for w in whats)
               and any("電腦：通訊" in w for w in whats) and any("電腦：瀏覽" in w for w in whats))
        expect("a pass through another app is not on the timeline", not any("Finder" in w for w in whats))
        expect("Kilo on the Mac is a chat with Kilo", any("電腦：跟 Kilo 對話" in w for w in whats))
        expect("the Mac is a source", out["sources"]["mac"] == "ok")
        expect("golem's deploy and incident are points on the line",
               ("10:30", None, "ops") in line and "部署上線：zyx-tw/golem sha-abc1234" in whats
               and "告警：made-up.zyx.tw：HTTP 502" in whats and not any("yesterday" in w for w in whats))
        expect("steps are told for the day", any("8時 1200" in w for w in out["untimed"]))
        expect("each failed source is named", out["sources"]["calendar"].startswith("failed") and out["sources"]["commits"].startswith("failed")
               and out["sources"]["finance"].startswith("failed") and out["sources"]["health"] == "ok")
        expect("no unknown time is put on sleep", not any(i["kind"] == "unknown" and i["start"] < "07:00" for i in out["timeline"]))

        week = run("week", DAY.isoformat())
        expect("the week adds up to 168 hours", abs(sum(week["hours"].values()) - 168) < 0.5 and week["total"] == 168.0)
        expect("the week has an unknown row", week["hours"].get("unknown", 0) > 100)
        expect("the week counts sleep, a meal and exercise", week["hours"].get("sleep", 0) >= 7.5
               and week["hours"].get("meal") == 0.5 and week["hours"].get("exercise") == 0.7)
        expect("the week does not ask GitHub", "commits" not in week["sources"])
        expect("the week counts the Mac by kind of work", week["hours"].get("development:made-up-repo", 0) >= 0.6
               and week["hours"].get("research") == 0.5 and week["hours"].get("browsing") == 0.2)
        today = run(DAY.isoformat(), now=at(11, 20))
        expect("time still to come is not unknown",
               not any(i["kind"] == "unknown" and i["end"] > "20:00" for i in today["timeline"]))
        later = run("week", DAY.isoformat(), now=at(11, 20))
        expect("the week ending today counts the rest as still to come, and still adds up",
               later["hours"].get("later") == 4.0 and later["total"] == 168.0)
        before = os.path.getsize(os.path.join(cache, "activity.jsonl"))
        run(DAY.isoformat())
        expect("a transcript read once is not read again", os.path.getsize(os.path.join(cache, "activity.jsonl")) == before)

    if failures:
        print(f"{len(failures)} failed")
        return 1
    print("all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
