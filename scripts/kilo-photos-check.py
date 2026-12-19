#!/usr/bin/env python3
"""Checks kilo-photos against a made-up phone: the jobs it queues, how it reads answers, places by name, the picture
`look` brings, and albums by title.

A thread plays the zyx app (ZyxApp/PhotoBook.swift) and kilod together, with a small made-up library: it reads each
new job from jobs.jsonl, does it, keeps a picture as kilod does (pictures/<job>.jpg) and appends the answer to
done.jsonl.
"""

import json
import os
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
JPEG = b"\xff\xd8\xff\xe0made-up"
failed = 0


def expect(what, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failed += 1


def asset(n, ts, lat=None, lon=None, kind="photo"):
    return {"id": f"{n:08X}-0000-0000-0000-000000000000/L0/001", "date": ts, "kind": kind, "width": 4032,
            "height": 3024, "latitude": lat, "longitude": lon}


class Phone:
    def __init__(self, folder):
        self.folder = folder
        # 2026-05-01 10:00 and 2026-05-02 23:30 Taipei, and one with no place.
        self.assets = [asset(1, 1777600800, 25.0330, 121.5654), asset(2, 1777735800, 24.7869, 120.9970),
                       asset(3, 1777000000, kind="screenshot")]
        self.albums = [{"id": "A1/L0/040", "title": "旅行", "count": 0, "kind": "album", "editable": True},
                       {"id": "A2/L0/040", "title": "重複", "count": 0, "kind": "album", "editable": True},
                       {"id": "A3/L0/040", "title": "重複", "count": 0, "kind": "album", "editable": True},
                       {"id": "S1/L0/040", "title": "Favorites", "count": 3, "kind": "smart", "editable": False}]
        self.members = {a["id"]: set() for a in self.albums}
        self.answering = True
        self.jobs = []
        self.seen = 0
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        while True:
            time.sleep(0.05)
            path = os.path.join(self.folder, "jobs.jsonl")
            if not self.answering or not os.path.exists(path):
                continue
            with open(path, encoding="utf-8") as f:
                jobs = [json.loads(line) for line in f]
            for job in jobs[self.seen:]:
                self.jobs.append(job)
                done = self.do(job)
                with open(os.path.join(self.folder, "done.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps(done, ensure_ascii=False) + "\n")
            self.seen = len(jobs)

    def album(self, id):
        a = next(x for x in self.albums if x["id"] == id)
        return dict(a, count=len(self.members[id]) if a["kind"] != "smart" else a["count"])

    def do(self, job):
        out = {"job": job["id"], "ok": True}
        op = job["op"]
        if op == "albums":
            out["albums"] = [self.album(a["id"]) for a in self.albums]
        elif op == "search":
            found = [a for a in self.assets
                     if a["date"] >= job.get("from", 0) and a["date"] < job.get("to", 9e9)
                     and (not job.get("kind") or a["kind"] == job["kind"])]
            if job.get("album"):
                found = [a for a in found if a["id"] in self.members.get(job["album"], ())]
            center = job.get("near")
            if job.get("where"):
                if job["where"] == "nowhere":
                    return {"job": job["id"], "ok": False, "error": "no_place"}
                center = {"latitude": 24.7869, "longitude": 120.9970}
                out["near"] = center
            if center:
                found = [a for a in found if a["latitude"] is not None
                         and abs(a["latitude"] - center["latitude"]) < job["meters"] / 111000]
            out["total"] = len(found)
            out["assets"] = found[job["offset"]:job["offset"] + job["limit"]]
            if job["offset"] + job["limit"] < len(found):
                out["next"] = job["offset"] + job["limit"]
        elif op == "look":
            a = next((x for x in self.assets if x["id"] == job["item"]), None)
            if not a:
                return {"job": job["id"], "ok": False, "error": "not_found"}
            os.makedirs(os.path.join(self.folder, "pictures"), exist_ok=True)
            with open(os.path.join(self.folder, "pictures", job["id"] + ".jpg"), "wb") as f:
                f.write(JPEG)
            out["assets"] = [a]
        elif op in ("add", "make"):
            if op == "make":
                new = f"N{len(self.albums)}/L0/040"
                self.albums.append({"id": new, "title": job["title"], "count": 0, "kind": "album", "editable": True})
                self.members[new] = set()
                job = dict(job, album=new)
            target = self.album(job["album"])
            if not target["editable"]:
                return {"job": job["id"], "ok": False, "error": "not_editable"}
            known = {a["id"] for a in self.assets}
            items = job.get("items") or []
            out["already"] = len([i for i in items if i in self.members[job["album"]]])
            out["missing"] = len([i for i in items if i not in known])
            self.members[job["album"]] |= {i for i in items if i in known}
            out["albums"] = [self.album(job["album"])]
        return out


def main():
    with tempfile.TemporaryDirectory() as tmp:
        state = os.path.join(tmp, "photos")
        places = os.path.join(tmp, "location")
        out = os.path.join(tmp, "out")
        os.makedirs(state)
        os.makedirs(places)
        with open(os.path.join(places, "places.json"), "w", encoding="utf-8") as f:
            json.dump([{"name": "測試的家", "lat": 24.7870, "lon": 120.9971, "radius": 150},
                       {"lat": 25.0330, "lon": 121.5654, "radius": 100, "ignore": True}], f, ensure_ascii=False)
        env = dict(os.environ, KILO_PHOTOS_DIR=state, KILO_PLACES_DIR=places, KILO_PHOTOS_OUT=out,
                   KILO_SOCKET=os.path.join(tmp, "none.sock"), KILO_PHOTOS_TZ="Asia/Taipei")
        phone = Phone(state)

        def cli(*args, wait=5):
            r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-photos"), *args, "--wait", str(wait)],
                               capture_output=True, text=True, env=env)
            return r.returncode, r.stdout + r.stderr

        code, text = cli("albums")
        expect("albums lists each, smart ones as taking none", code == 0 and "旅行  0 pictures (album)" in text
               and "(smart, takes none)" in text)

        code, text = cli("search", "--from", "2026-05-01", "--to", "2026-05-01")
        job = phone.jobs[-1]
        expect("a day in Taipei is from its midnight to the next", job["from"] == 1777564800 and job["to"] == 1777651200)
        expect("search finds the picture of that day", code == 0 and "1 pictures" in text and "00000001-" in text
               and "2026-05-01 10:00" in text)
        expect("an ignored spot names nothing", "25.0330,121.5654" in text)
        expect("search pages", job["offset"] == 0 and job["limit"] == 50)

        code, text = cli("search", "--place", "測試的家")
        job = phone.jobs[-1]
        expect("a named place is its coordinate and radius", job["near"] == {"latitude": 24.787, "longitude": 120.9971}
               and job["meters"] == 150)
        expect("and a picture there carries the name", code == 0 and "測試的家" in text and "00000002-" in text)
        code, text = cli("search", "--place", "nowhere")
        expect("an unknown place names the known ones", code != 0 and "測試的家" in text)

        code, text = cli("search", "--where", "新竹", "--km", "5", "--json")
        job = phone.jobs[-1]
        data = json.loads(text)
        expect("words go to the phone's map", job["where"] == "新竹" and job["meters"] == 5000 and "near" not in job)
        expect("and json carries the point and the name", data["near"]["latitude"] == 24.7869
               and data["assets"][0]["place"] == "測試的家")
        code, text = cli("search", "--where", "nowhere")
        expect("no place on the map is refused with why", code == 1 and "no_place" in text)
        code, text = cli("search", "--near", "25.0331,121.5655")
        expect("--near is 1 km unless told", phone.jobs[-1]["meters"] == 1000 and "00000001-" in text)
        code, text = cli("search", "--km", "3")
        expect("--km alone is refused", code != 0 and "--km goes with" in text)
        code, text = cli("search", "--kind", "screenshot", "--limit", "1")
        expect("a kind goes to the phone", phone.jobs[-1]["kind"] == "screenshot" and "screenshot" in text)
        cli("search", "--limit", "1", "--page", "2")
        expect("a page is an offset", phone.jobs[-1]["offset"] == 1)

        target = "00000002-0000-0000-0000-000000000000/L0/001"
        code, text = cli("look", target)
        path = text.splitlines()[0] if text else ""
        expect("look saves the picture and prints its path", code == 0 and path.startswith(out)
               and open(path, "rb").read() == JPEG and phone.jobs[-1]["size"] == 1568)
        expect("its file is the person's alone", os.stat(path).st_mode & 0o777 == 0o600)
        code, text = cli("look", "nope/L0/001")
        expect("look at a missing one is refused", code == 1 and "not_found" in text)

        code, text = cli("add", "旅行", target, "00000009-0000-0000-0000-000000000000/L0/001")
        expect("add by title, naming the missing", code == 0 and "now 1 pictures" in text and "1 ids the library" in text
               and phone.jobs[-1]["album"] == "A1/L0/040")
        code, text = cli("add", "旅行", target)
        expect("adding again says so", "1 were in it already" in text)
        code, text = cli("add", "重複", target)
        expect("a title 2 albums share is refused", code != 0 and "2 albums are titled" in text)
        code, text = cli("add", "S1/L0/040", target)
        expect("a smart album takes none", code == 1 and "not_editable" in text)
        code, text = cli("add", "A1/L0/040", target, target)
        expect("an id twice is refused before the phone", code != 0 and "different picture ids" in text)
        code, text = cli("search", "--album", "旅行")
        expect("search in an album", phone.jobs[-1]["album"] == "A1/L0/040" and "1 pictures" in text)

        code, text = cli("make", "test: 新相簿", target)
        expect("make with pictures", code == 0 and "made: test: 新相簿, now 1 pictures" in text)

        phone.answering = False
        code, text = cli("search", wait=1)
        expect("no answer to a read is 4", code == 4 and "no answer" in text)
        code, text = cli("make", "test: 等", wait=1)
        expect("a write the phone has not done waits", code == 4 and "queued" in text)
        code, text = cli("jobs")
        expect("jobs shows what waits", "make    waiting" in text and "search  done" in text)

    print("all ok" if not failed else f"{failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
