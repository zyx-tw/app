#!/usr/bin/env python3
"""Checks kilo-agenda against a made-up phone: the jobs it queues, how it reads answers, and what it refuses.

A thread plays the zyx app: it reads each new job from jobs.jsonl and appends the answer a test gives to done.jsonl.
"""

import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
ZONE = ZoneInfo("Asia/Taipei")
failed = 0


def expect(what, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failed += 1


class Phone:
    """Answers each new job with `reply(job)`; None leaves it unanswered."""

    def __init__(self, folder):
        self.folder = folder
        self.reply = lambda job: None
        self.seen = 0
        self.stop = False
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()

    def jobs(self):
        try:
            with open(os.path.join(self.folder, "jobs.jsonl"), encoding="utf-8") as f:
                return [json.loads(line) for line in f]
        except FileNotFoundError:
            return []

    def run(self):
        while not self.stop:
            jobs = self.jobs()
            for job in jobs[self.seen:]:
                done = self.reply(job)
                if done is not None:
                    with open(os.path.join(self.folder, "done.jsonl"), "a", encoding="utf-8") as f:
                        f.write(json.dumps(dict(done, job=job["id"]), ensure_ascii=False) + "\n")
            self.seen = len(jobs)
            time.sleep(0.05)


def run(folder, *args, wait="3"):
    p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-agenda"), *args, "--wait", wait, "--no-wake"],
                       capture_output=True, text=True, env=dict(os.environ, KILO_AGENDA_DIR=folder))
    return p.returncode, p.stdout + p.stderr


MILK = {"id": "R-1", "kind": "reminder", "title": "test: 買牛奶", "list": "提醒事項", "completed": False,
        "due": dt.datetime(2026, 12, 20, tzinfo=ZONE).timestamp(), "allDay": True, "modified": 1797000000.0}
TALK = {"id": "E-1", "kind": "event", "title": "test: 讀書會", "list": "行事曆",
        "start": dt.datetime(2026, 12, 18, 14, 0, tzinfo=ZONE).timestamp(),
        "end": dt.datetime(2026, 12, 18, 15, 0, tzinfo=ZONE).timestamp(), "modified": 1797000100.0}
WEEKLY = dict(TALK, id="E-2", recurring=True)


def main():
    with tempfile.TemporaryDirectory() as folder:
        phone = Phone(folder)

        # Nobody answers: a list says so, a write stays queued.
        code, out = run(folder, "reminders", wait="0")
        expect("a list nobody answers exits 4", code == 4 and "no answer" in out)
        job = phone.jobs()[-1]
        expect("a list job holds a window and ends in 10 minutes",
               job["op"] == "list" and job["kind"] == "reminder" and job["from"] < job["to"]
               and 590 < job["until"] - time.time() <= 600 and "completed" not in job)
        code, out = run(folder, "add", "reminder", "test: 買牛奶", "--due", "2026-12-20", wait="0")
        expect("an add nobody answers stays queued (exit 4)", code == 4 and "queued" in out)
        job = phone.jobs()[-1]
        expect("a reminder due on a day is all-day at local midnight, handed out for a day",
               job["fields"] == {"title": "test: 買牛奶", "due": MILK["due"], "allDay": True}
               and 86000 < job["until"] - time.time() <= 86400)
        code, out = run(folder, "jobs")
        expect("jobs lists both as waiting", code == 0 and out.count("waiting") == 2)

        # The phone answers.
        phone.reply = lambda job: ({"ok": True, "items": [MILK], "lists": [{"title": "提醒事項", "kind": "reminder",
                                                                        "writable": True, "isDefault": True}]}
                                   if job["kind"] == "reminder" else
                                   {"ok": True, "items": [TALK, WEEKLY],
                                    "lists": [{"title": "台灣假日", "kind": "event", "writable": False}]})
        code, out = run(folder, "reminders", "--done", "--days", "3")
        expect("reminders prints each with its id", code == 0 and "[ ] test: 買牛奶" in out and "id R-1" in out)
        job = phone.jobs()[-1]
        expect("--done asks for the completed ones too", job.get("completed") is True)
        code, out = run(folder, "events", "--from", "2026-12-18", "--days", "1")
        expect("events prints the time and marks a repeating one",
               code == 0 and "2026-12-18 Fri 14:00-15:00  test: 讀書會" in out and "repeats" in out)
        job = phone.jobs()[-1]
        expect("events starts the window at the day's midnight",
               job["from"] == dt.datetime(2026, 12, 18, tzinfo=ZONE).timestamp() and job["to"] - job["from"] == 86400)
        code, out = run(folder, "lists")
        expect("lists shows the default and the read-only ones", code == 0 and "(default)" in out and "(read only)" in out)

        # Edits name what Kilo saw.
        phone.reply = lambda job: {"ok": True, "items": [dict(MILK, completed=True, modified=1797000500.0)]}
        code, out = run(folder, "done", "R-1")
        job = phone.jobs()[-1]
        expect("done completes a reminder, naming its last change as seen",
               code == 0 and "[x] test: 買牛奶" in out and job["op"] == "edit" and job["item"] == "R-1"
               and job["seen"] == MILK["modified"] and job["fields"] == {"completed": True})
        code, _ = run(folder, "done", "R-1", "--undo")
        job = phone.jobs()[-1]
        expect("the next edit names the change the last answer gave", code == 0 and job["seen"] == 1797000500.0
               and job["fields"] == {"completed": False})
        code, out = run(folder, "done", "E-1")
        expect("done refuses an event", code != 0 and "reminder" in out)
        code, out = run(folder, "done", "R-404")
        expect("an item never listed is refused before any job", code != 0 and "list first" in out)

        phone.reply = lambda job: {"ok": True, "items": [dict(TALK, title="test: 讀書會 2")]}
        code, _ = run(folder, "edit", "E-1", "--title", "test: 讀書會 2", "--start", "2026-12-18 16:00", "--clear", "notes")
        job = phone.jobs()[-1]
        expect("edit sends the fields and what to empty",
               code == 0 and job["kind"] == "event" and job["fields"] == {
                   "title": "test: 讀書會 2", "start": dt.datetime(2026, 12, 18, 16, tzinfo=ZONE).timestamp(),
                   "allDay": False} and job["clear"] == ["notes"])
        code, out = run(folder, "edit", "E-1", "--due", "2026-12-19")
        expect("an event takes no due date", code != 0 and "--start" in out)
        code, out = run(folder, "edit", "R-1", "--start", "10:00")
        expect("a reminder takes no start", code != 0 and "--due" in out)
        code, out = run(folder, "edit", "R-1")
        expect("an edit with nothing to change is refused", code != 0 and "nothing" in out)

        # Refusals say why.
        phone.reply = lambda job: {"ok": False, "error": "changed"}
        code, out = run(folder, "done", "R-1")
        expect("a change on the phone since is refused with how to go on", code == 1 and "list again" in out)
        phone.reply = lambda job: {"ok": False, "error": "recurring"}
        code, out = run(folder, "edit", "E-2", "--title", "x")
        expect("a repeating event is left to Calendar", code == 1 and "Calendar" in out)
        phone.reply = lambda job: {"ok": False, "error": "not_allowed"}
        code, out = run(folder, "reminders")
        expect("not allowed tells to ask the person", code == 1 and "allow" in out)

        # Adds.
        phone.reply = lambda job: {"ok": True, "items": [TALK]}
        code, _ = run(folder, "add", "event", "test: 讀書會", "--start", "2026-12-18 14:00", "--minutes", "90",
                      "--location", "EC 517")
        job = phone.jobs()[-1]
        expect("an event takes a start and a length",
               code == 0 and job["fields"]["end"] - job["fields"]["start"] == 5400
               and job["fields"]["location"] == "EC 517" and "allDay" not in job["fields"])
        code, _ = run(folder, "add", "event", "test: 運動會", "--start", "2026-12-18", "--end", "2026-12-19")
        job = phone.jobs()[-1]
        expect("an all-day event ends at the end of its last day",
               code == 0 and job["fields"]["allDay"] is True
               and job["fields"]["end"] == dt.datetime(2026, 12, 20, tzinfo=ZONE).timestamp() - 1)
        count = len(phone.jobs())
        code, out = run(folder, "add", "event", "test: x")
        expect("an event without a start is refused before any job", code != 0 and len(phone.jobs()) == count)
        code, out = run(folder, "add", "reminder", "test: x", "--start", "10:00")
        expect("a reminder takes no start", code != 0 and "--due" in out)
        code, out = run(folder, "add", "reminder", "   ")
        expect("an empty title is refused", code != 0)
        code, out = run(folder, "add", "reminder", "test: x", "--due", "tomorrow")
        expect("a time it cannot read is refused", code != 0 and "YYYY-MM-DD" in out)

        phone.stop = True
    print("all good" if not failed else f"{failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
