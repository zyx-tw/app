#!/usr/bin/env python3
"""Checks kilo-contacts against a made-up phone: the jobs it queues, how it reads answers, the duplicates it finds,
the batch log and the undo.

A thread plays the zyx app with a small address book of made-up people: it reads each new job from jobs.jsonl, does it
the way ZyxApp/ContactsBook.swift does (fill only adds, change and delete name the card as seen), and appends the
answer to done.jsonl.
"""

import copy
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SINGLES = ["givenName", "familyName", "middleName", "nickname", "organization", "department", "jobTitle", "birthday"]
MULTI = ["phones", "emails", "urls", "profiles", "addresses"]
failed = 0


def expect(what, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failed += 1


def digest(card):
    body = {k: v for k, v in card.items() if k not in ("id", "digest")}
    return hashlib.sha256(json.dumps(body, sort_keys=True, ensure_ascii=False).encode()).hexdigest()[:16]


def key(kind, item):
    if kind == "phones":
        return re.sub(r"\D", "", item["value"])[-9:]
    if kind in ("emails", "urls"):
        return item["value"].lower()
    if kind == "profiles":
        return (item["service"].lower(), item["username"].lower())
    return tuple(item.get(k) for k in ("street", "city", "state", "postalCode", "country"))


class Phone:
    """The made-up iPhone. `answering` False leaves new jobs unanswered."""

    def __init__(self, folder, book):
        self.folder = folder
        self.book = {c["id"]: c for c in book}
        self.added = {}
        self.answering = True
        self.limited = False
        self.seen = 0
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()

    def jobs(self):
        try:
            with open(os.path.join(self.folder, "jobs.jsonl"), encoding="utf-8") as f:
                return [json.loads(line) for line in f]
        except FileNotFoundError:
            return []

    def card(self, cid):
        card = copy.deepcopy(self.book[cid])
        card["digest"] = digest(card)
        return card

    def answer(self, job):
        op, cid = job["op"], job.get("item")
        if op == "list":
            ids = list(self.book)
            page = ids[job["offset"]:job["offset"] + job["limit"]]
            nxt = job["offset"] + job["limit"] if job["offset"] + job["limit"] < len(ids) else None
            return {"ok": True, "cards": [self.card(c) for c in page], "total": len(ids), "next": nxt}
        if op == "search":
            q = job["query"].lower()
            hits = [c for c in self.book if q in json.dumps(self.book[c], ensure_ascii=False).lower()]
            return {"ok": True, "cards": [self.card(c) for c in hits], "total": len(hits)}
        if op == "add":
            if job["id"] in self.added:
                return {"ok": True, "cards": [self.card(self.added[job["id"]])]}
            cid = f"NEW-{len(self.added) + 1}"
            self.book[cid] = dict({"id": cid}, **{k: v for k, v in job["fields"].items() if k != "photo"})
            self.added[job["id"]] = cid
            return {"ok": True, "cards": [self.card(cid)]}
        if cid not in self.book:
            return {"ok": False, "error": "not_found"}
        before = self.card(cid)
        if op == "get":
            card = self.card(cid)
            if job.get("geocode"):
                for a in card.get("addresses") or []:
                    a["latitude"], a["longitude"] = 24.786, 120.997
            return {"ok": True, "cards": [card]}
        if op == "delete":
            if cid not in self.added.values():
                return {"ok": False, "error": "not_ours"}
            if job["seen"] != before["digest"]:
                return {"ok": False, "error": "changed", "before": before}
            del self.book[cid]
            return {"ok": True, "before": before}
        contact = self.book[cid]
        fields = job.get("fields") or {}
        if op == "fill":
            for k in SINGLES:
                if k in fields and contact.get(k) not in (None, fields[k]):
                    return {"ok": False, "error": "occupied", "before": before}
            for k in SINGLES:
                if k in fields and contact.get(k) is None:
                    contact[k] = fields[k]
        else:
            if job["seen"] != before["digest"]:
                return {"ok": False, "error": "changed", "before": before}
            for k in SINGLES:
                if k in fields:
                    contact[k] = fields[k]
            for kind, items in (job.get("remove") or {}).items():
                keys = {key(kind, i) for i in items}
                left = [i for i in contact.get(kind, []) if key(kind, i) not in keys]
                if len(contact.get(kind, [])) - len(left) < len(keys):
                    self.book[cid] = json.loads(json.dumps(before)); self.book[cid].pop("digest")
                    return {"ok": False, "error": "changed", "before": before}
                contact[kind] = left
                if not left:
                    contact.pop(kind)
            for k in job.get("clear") or []:
                contact.pop(k, None)
        for kind in MULTI:
            for item in fields.get(kind) or []:
                if all(key(kind, i) != key(kind, item) for i in contact.get(kind, [])):
                    contact.setdefault(kind, []).append(item)
        return {"ok": True, "cards": [self.card(cid)], "before": before}

    def run(self):
        while True:
            jobs = self.jobs()
            for job in jobs[self.seen:]:
                if not self.answering:
                    continue
                done = dict(self.answer(job), job=job["id"])
                if self.limited:
                    done["limited"] = True
                with open(os.path.join(self.folder, "done.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps(done, ensure_ascii=False) + "\n")
            self.seen = len(jobs)
            time.sleep(0.05)


def run(folder, *args, wait="5"):
    p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-contacts"), *args, "--wait", wait, "--no-wake"],
                       capture_output=True, text=True, env=dict(os.environ, KILO_CONTACTS_DIR=folder))
    return p.returncode, p.stdout + p.stderr


BOOK = [
    {"id": "C-1", "familyName": "test:", "givenName": "甲", "phones": [{"label": "mobile", "value": "0912-000-111"}]},
    {"id": "C-2", "familyName": "test:", "givenName": "乙", "emails": [{"value": "b@example.com"}],
     "jobTitle": "教授"},
    {"id": "C-3", "familyName": "test:", "givenName": "甲 ", "phones": [{"value": "+886 912 000 111"}]},
    {"id": "C-4", "organization": "test: 公司", "emails": [{"value": "B@example.com"}]},
    {"id": "C-5", "familyName": "test:", "givenName": "丙"},
]


def main():
    with tempfile.TemporaryDirectory() as folder:
        phone = Phone(folder, BOOK)
        state = folder

        code, out = run(state, "search", "甲")
        expect("search lists both 甲", code == 0 and "C-1" in out and "C-3" in out)

        phone.answering = False
        code, out = run(state, "search", "甲", wait="0")
        expect("a read nobody answers exits 4", code == 4 and "no answer" in out)
        code, out = run(state, "fill", "C-1", "--nickname", "q", wait="0")
        expect("a write nobody answers stays queued", code == 4 and "queued" in out)
        phone.answering = True
        time.sleep(0.3)

        # Duplicates: the same number written 2 ways, a mail in 2 cases, and the same name with a space.
        code, out = run(state, "dupes", "--json")
        groups = json.loads(out) if code == 0 else []
        ids = sorted(sorted(c["id"] for c in g["cards"]) for g in groups)
        expect("dupes finds the number, the mail and the name", ids == [["C-1", "C-3"], ["C-2", "C-4"]])
        expect("and says why", any(set(g["reasons"]) == {"phone", "name"} for g in groups))

        # Fill: adds, and refuses to replace.
        code, out = run(state, "fill", "C-2", "--email", "school=b@school.example", "--profile", "GitHub=test-b",
                        "--source", "portal", "--batch", "t1")
        expect("fill adds a mail and a profile", code == 0 and "+ email b@school.example" in out and "(portal)" in out)
        code, out = run(state, "fill", "C-2", "--title", "碩士生", "--batch", "t1")
        expect("fill refuses to replace a title", code == 1 and "occupied" in out)
        expect("and the phone kept it", phone.book["C-2"]["jobTitle"] == "教授")
        code, out = run(state, "fill", "C-1", "--phone", "0912000111", "--batch", "t1")
        expect("the same number written another way adds nothing", code == 0 and "nothing new" in out)

        # A plan: by mail, by number, and one that matches 2 contacts.
        plan = os.path.join(folder, "plan.json")
        with open(plan, "w", encoding="utf-8") as f:
            json.dump([{"match": "B@school.example", "fields": {"department": "test: 113"}, "source": "portal"},
                       {"match": "0912000111", "fields": {"nickname": "x"}},
                       {"id": "C-5", "fields": {"jobTitle": "碩士生", "emails": [{"value": "c@example.com"}]},
                        "source": "mail signature"}], f, ensure_ascii=False)
        code, out = run(state, "fill-plan", plan, "--batch", "t2")
        expect("a plan skips a match of 2 contacts", "skipped 0912000111: 2 contacts" in out)
        expect("and fills the rest", code == 0 and phone.book["C-5"].get("jobTitle") == "碩士生"
               and phone.book["C-2"].get("department") == "test: 113")
        big = os.path.join(folder, "big.json")
        with open(big, "w") as f:
            json.dump([{"id": "C-5", "fields": {"nickname": "y"}}] * 51, f)
        code, out = run(state, "fill-plan", big)
        expect("a plan over 50 is refused", code != 0 and "at most 50" in out)

        code, out = run(state, "log", "t2")
        expect("the log names each write and its source", "department test: 113 (portal)" in out
               and "+ email c@example.com (mail signature)" in out)

        # Undo the plan: what it wrote comes off, the rest stays.
        code, out = run(state, "undo", "t2")
        expect("undo takes the plan back", code == 0 and "department" not in phone.book["C-2"]
               and "jobTitle" not in phone.book["C-5"] and "emails" not in phone.book["C-5"])
        expect("and keeps what came before", phone.book["C-2"]["jobTitle"] == "教授"
               and len(phone.book["C-2"]["emails"]) == 2)

        # Change needs --agreed and the card as seen; a change on the phone since is refused.
        code, out = run(state, "change", "C-2", "--title", "副教授")
        expect("change without --agreed is refused", code != 0 and "--agreed" in out)
        phone.book["C-2"]["nickname"] = "changed on the phone"
        code, out = run(state, "change", "C-2", "--title", "副教授", "--agreed")
        expect("a change over the person's own edit is refused", code == 1 and "changed" in out)
        run(state, "show", "C-2")
        code, out = run(state, "change", "C-2", "--title", "副教授", "--remove-email", "b@school.example", "--agreed",
                        "--batch", "t3")
        expect("change replaces and removes", code == 0 and phone.book["C-2"]["jobTitle"] == "副教授"
               and len(phone.book["C-2"]["emails"]) == 1)
        code, out = run(state, "undo", "t3")
        expect("undo of a change puts both back", code == 0 and phone.book["C-2"]["jobTitle"] == "教授"
               and len(phone.book["C-2"]["emails"]) == 2)
        # One change that takes a number off and writes it again in another format (#366), and its undo.
        run(state, "show", "C-1")
        code, out = run(state, "change", "C-1", "--agreed", "--remove-phone", "0912-000-111",
                        "--phone", "mobile=+886912000111", "--batch", "t3b")
        expect("change rewrites a number in another format", code == 0
               and phone.book["C-1"].get("phones") == [{"label": "mobile", "value": "+886912000111"}])
        code, out = run(state, "undo", "t3b")
        expect("and its undo puts the old one back", code == 0
               and phone.book["C-1"].get("phones") == [{"label": "mobile", "value": "0912-000-111"}])

        # Add, then undo: only a contact Kilo added is deleted.
        code, out = run(state, "add", "--given", "丁", "--family", "test:", "--email", "d@example.com", "--batch", "t4")
        expect("add makes a contact", code == 0 and "new contact" in out and "NEW-1" in phone.book)
        code, out = run(state, "undo", "t4")
        expect("undo of an add deletes it", code == 0 and "NEW-1" not in phone.book)
        code, out = run(state, "add", "--title", "x")
        expect("a contact needs a name", code != 0 and "needs --given" in out)

        # Undo names the card the job left, not the newest one Kilo read: the person's own later edit stays.
        code, out = run(state, "fill", "C-5", "--nickname", "test: 小丙", "--batch", "t5")
        phone.book["C-5"]["jobTitle"] = "edited on the phone"
        run(state, "show", "C-5")
        code, out = run(state, "undo", "t5")
        expect("undo over the person's later edit is refused", code == 1 and "changed" in out
               and phone.book["C-5"].get("jobTitle") == "edited on the phone"
               and phone.book["C-5"].get("nickname") == "test: 小丙")
        code, out = run(state, "add", "--given", "戊", "--family", "test:", "--batch", "t6")
        added = next(c for c in phone.book if c.startswith("NEW-") and phone.book[c].get("givenName") == "戊")
        phone.book[added]["phones"] = [{"value": "0912000999"}]
        run(state, "show", added)
        code, out = run(state, "undo", "t6")
        expect("undo of an add the person edited since keeps it", code == 1 and "changed" in out and added in phone.book)

        # 2 jobs of one batch on one contact: the older undo expects the card the newer undo left.
        code, out = run(state, "fill", "C-1", "--org", "test: 甲社", "--batch", "t7")
        code2, out2 = run(state, "fill", "C-1", "--title", "test: 社長", "--batch", "t7")
        code, out = run(state, "undo", "t7")
        expect("undo of 2 fills on one contact takes both back", code == 0 and code2 == 0
               and "organization" not in phone.book["C-1"] and "jobTitle" not in phone.book["C-1"])

        # Places from a card's addresses, printed only.
        phone.book["C-5"]["addresses"] = [{"label": "home", "street": "test 路 1 號", "city": "新竹市"}]
        code, out = run(state, "places", "C-5")
        expect("places prints kilo-places lines", code == 0 and 'kilo-places place add "home" --lat 24.786000' in out)

        phone.limited = True
        code, out = run(state, "search", "甲")
        expect("limited access is said", "only some contacts" in out)

        with open(os.path.join(state, "jobs.jsonl"), encoding="utf-8") as f:
            jobs = [json.loads(line) for line in f]
        expect("every job has an id and an until", all(j.get("id") and j.get("until") for j in jobs))
        expect("the folder is the person's alone", oct(os.stat(state).st_mode & 0o777) == "0o700")
    print(f"{failed} failed" if failed else "all passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
