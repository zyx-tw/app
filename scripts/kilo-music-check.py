#!/usr/bin/env python3
"""Checks kilo-music against a made-up phone: the jobs it queues, how it reads answers, playlists by name, catalog
songs, how long each kind of job waits, and the same commands over MCP.

A thread plays the zyx app (ZyxApp/MusicBox.swift) and kilod together, with a small made-up library: it reads each
new job from jobs.jsonl, does it and appends the answer to done.jsonl.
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


def expect(what, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failed += 1


def song(n, title, artist, played=None, plays=0, added=1777000000):
    return {"id": f"i.SONG{n}", "title": title, "artist": artist, "album": "測試專輯", "duration": 200 + n,
            "added": added + n, "played": played, "plays": plays}


class Phone:
    def __init__(self, folder):
        self.folder = folder
        # 2026-05-01 10:00 Taipei is 1777600800.
        self.songs = [song(1, "晴天", "測試歌手", played=1777600800, plays=9),
                      song(2, "Alpha", "Made Up", played=1777500000, plays=3),
                      song(3, "Never", "Made Up")]
        self.lists = [{"id": "p.MINE", "name": "跑步", "editable": True, "songs": ["i.SONG2"]},
                      {"id": "p.TWO1", "name": "重複", "editable": True, "songs": []},
                      {"id": "p.TWO2", "name": "重複", "editable": True, "songs": []},
                      {"id": "p.APPLE", "name": "Apple 精選", "editable": False, "songs": []}]
        self.catalog = [{"id": str(1000 + n), "title": f"Catalog {n}", "artist": "Made Up Band", "album": "Far",
                         "duration": 180.0} for n in range(30)]
        self.state = {"state": "paused", "song": self.songs[1], "time": 31.0}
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
                with open(os.path.join(self.folder, "done.jsonl"), "a", encoding="utf-8") as f:
                    f.write(json.dumps(self.do(job), ensure_ascii=False) + "\n")
            self.seen = len(jobs)

    def page(self, job, items):
        out = items[job["offset"]:job["offset"] + job["limit"]]
        return out, (job["offset"] + job["limit"] if len(out) == job["limit"] else None)

    def plist(self, p):
        return {"id": p["id"], "name": p["name"], "count": len(p["songs"])}

    def do(self, job):
        out = {"job": job["id"], "ok": True}
        op = job["op"]
        find = {p["id"]: p for p in self.lists}
        if op == "songs":
            found = [s for s in self.songs if not job.get("text") or job["text"] in s["title"] + s["artist"]]
            key = {"title": lambda s: s["title"], "played": lambda s: -(s["played"] or 0),
                   "count": lambda s: -s["plays"], "added": lambda s: -s["added"]}[job.get("sort", "title")]
            out["songs"], out["next"] = self.page(job, sorted(found, key=key))
        elif op == "search":
            found = [s for s in self.catalog if job["text"].lower() in (s["title"] + s["artist"]).lower()]
            out["songs"], out["next"] = self.page(job, found)
        elif op == "playlists":
            out["playlists"], out["next"] = self.page(job, [self.plist(p) for p in self.lists])
        elif op == "tracks":
            p = find.get(job["playlist"])
            if not p:
                return {"job": job["id"], "ok": False, "error": "not_found"}
            out["songs"], out["next"] = self.page(job, [s for s in self.songs if s["id"] in p["songs"]])
            out["playlists"] = [self.plist(p)]
        elif op in ("add", "make"):
            if op == "make":
                p = {"id": f"p.NEW{len(self.lists)}", "name": job["name"], "editable": True, "songs": []}
                self.lists.append(p)
            else:
                p = find.get(job["playlist"])
                if not p:
                    return {"job": job["id"], "ok": False, "error": "not_found"}
            if not p["editable"]:
                return {"job": job["id"], "ok": False, "error": "not_editable"}
            known = {s["id"] for s in self.songs + self.catalog}
            items = job.get("items") or []
            out["already"] = len([i for i in items if i in p["songs"]])
            out["missing"] = len([i for i in items if i not in known])
            p["songs"] += [i for i in items if i in known and i not in p["songs"]]
            out["playlists"] = [self.plist(p)]
        elif op == "play":
            if job.get("song") or job.get("items"):
                ids = job.get("items") or [job["song"]]
                found = [s for i in ids for s in self.songs + self.catalog if s["id"] == i]
                if not found:
                    return {"job": job["id"], "ok": False, "error": "not_found"}
                self.state = {"state": "playing", "song": found[0], "time": 0.0}
                if len(found) < len(ids):
                    out["missing"] = len(ids) - len(found)
            else:
                self.state = dict(self.state, state="playing")
            out["now"] = self.state
        elif op == "pause":
            self.state = dict(self.state, state="paused")
            out["now"] = self.state
        elif op == "now":
            out["now"] = self.state
        return out


def main():
    with tempfile.TemporaryDirectory() as tmp:
        state = os.path.join(tmp, "music")
        os.makedirs(state)
        env = dict(os.environ, KILO_MUSIC_DIR=state, KILO_SOCKET=os.path.join(tmp, "none.sock"),
                   KILO_MUSIC_TZ="Asia/Taipei")
        phone = Phone(state)

        def cli(*args, wait=5):
            r = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-music"), *args, "--wait", str(wait)],
                               capture_output=True, text=True, env=env)
            return r.returncode, r.stdout + r.stderr

        code, text = cli("songs")
        job = phone.jobs[-1]
        expect("songs are A to Z in pages", code == 0 and job["sort"] == "title" and job["offset"] == 0
               and job["limit"] == 50 and text.splitlines()[0].startswith("Alpha"))
        code, text = cli("songs", "--text", "晴天", "--sort", "count", "--limit", "1", "--page", "2")
        job = phone.jobs[-1]
        expect("words, an order and a page go to the phone", job["text"] == "晴天" and job["sort"] == "count"
               and job["offset"] == 1 and "no songs" in text)
        code, text = cli("songs", "--sort", "count", "--limit", "1")
        expect("most played shows its count and the next page", "9 plays" in text and "more: --page 2" in text)

        code, text = cli("recent")
        rows = text.splitlines()
        expect("recent is the last played first, in Taipei, never-played left out",
               code == 0 and phone.jobs[-1]["sort"] == "played" and rows[0].startswith("晴天")
               and "played 2026-05-01 10:00" in rows[0] and "Never" not in text)

        code, text = cli("playlists", "--sort", "played")
        expect("playlists list with ids", code == 0 and "跑步  p.MINE" in text and phone.jobs[-1]["sort"] == "played")
        code, text = cli("playlists", "--sort", "name")
        expect("by name is the phone's title order", phone.jobs[-1]["sort"] == "title")

        code, text = cli("playlist", "跑步")
        expect("a playlist by name: its songs", code == 0 and phone.jobs[-1]["playlist"] == "p.MINE"
               and "跑步: 1 songs" in text and "Alpha" in text)
        before = len(phone.jobs)
        cli("playlist", "p.MINE")
        expect("a playlist id asks nothing first", len(phone.jobs) == before + 1)
        code, text = cli("playlist", "重複")
        expect("a name 2 playlists share is refused", code != 0 and "2 playlists are named" in text)
        code, text = cli("playlist", "p.GONE")
        expect("a missing playlist is refused with why", code == 1 and "not_found" in text)

        code, text = cli("add", "跑步", "i.SONG1", "i.SONG2", "i.NOPE")
        job = phone.jobs[-1]
        expect("add names the songs in order", job["items"] == ["i.SONG1", "i.SONG2", "i.NOPE"]
               and job["until"] - time.time() > 80000)
        expect("and says what was there and what is missing", code == 0 and "now 2 songs" in text
               and "1 were in it already" in text and "1 ids neither the library" in text)
        code, text = cli("add", "p.APPLE", "i.SONG1")
        expect("a playlist that takes none is refused with why", code == 1 and "not_editable" in text)
        code, text = cli("add", "p.MINE", "i.SONG1", "i.SONG1")
        expect("a song twice is refused before the phone", code != 0 and "different song ids" in text)

        code, text = cli("make", "test: 清單", "i.SONG3")
        expect("make with songs", code == 0 and "made: test: 清單, now 1 songs" in text)

        code, text = cli("now")
        expect("now says the state and the song", code == 0 and text.startswith("paused: Alpha") and "at 0:31" in text)
        code, text = cli("play", "--song", "i.SONG1")
        job = phone.jobs[-1]
        expect("play a song, which waits 2 minutes at most", code == 0 and job["song"] == "i.SONG1"
               and job["until"] - time.time() < 130 and text.startswith("playing: 晴天"))
        code, text = cli("play", "--playlist", "跑步")
        expect("play a playlist by name", phone.jobs[-1].get("playlist") == "p.MINE")
        code, text = cli("pause")
        expect("pause", code == 0 and text.startswith("paused:"))
        cli("play")
        expect("play with nothing named goes on", set(phone.jobs[-1]) == {"id", "op", "until"})
        code, text = cli("play", "--song", "i.SONG1", "--playlist", "跑步")
        expect("a song and a playlist at once is refused", code != 0)

        code, text = cli("search", "made up band", "--limit", "25", "--page", "2")
        job = phone.jobs[-1]
        expect("search asks the catalog in pages of up to 25", code == 0 and job["op"] == "search"
               and job["text"] == "made up band" and job["offset"] == 25 and job["limit"] == 25
               and text.splitlines()[0].endswith("1025"))
        code, text = cli("search", "x", "--limit", "26")
        expect("a catalog page over 25 is refused before the phone", code != 0)
        code, text = cli("search", "Catalog 3", "--json")
        expect("search answers as json", code == 0 and json.loads(text)["songs"][0]["id"] == "1003")
        code, text = cli("play", "--songs", "1001", "i.SONG1", "1002", "1999")
        job = phone.jobs[-1]
        expect("play several songs in order, catalog and library", code == 0
               and job["items"] == ["1001", "i.SONG1", "1002", "1999"] and "song" not in job
               and text.startswith("1 of the songs named were not found") and "Catalog 1" in text)
        code, text = cli("play", "--songs", "1001", "--song", "1002")
        expect("songs and a song at once is refused", code != 0)
        code, text = cli("add", "跑步", "1004", "1005")
        expect("add takes catalog ids", code == 0 and phone.jobs[-1]["items"] == ["1004", "1005"] and "now 4 songs" in text)
        code, text = cli("make", "test: 推薦", "1006", "1007", "1008")
        expect("make takes catalog ids", code == 0 and "made: test: 推薦, now 3 songs" in text)

        mcp = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kilo-music"), "mcp"], env=env, text=True,
                             capture_output=True, timeout=60, input="\n".join(json.dumps(m) for m in [
                                 {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
                                 {"jsonrpc": "2.0", "method": "notifications/initialized"},
                                 {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                                 {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
                                  "params": {"name": "music_search", "arguments": {"words": "Catalog 2", "limit": 3}}},
                                 {"jsonrpc": "2.0", "id": 4, "method": "tools/call",
                                  "params": {"name": "music_play", "arguments": {"songs": ["1009", "1010"]}}},
                                 {"jsonrpc": "2.0", "id": 5, "method": "tools/call",
                                  "params": {"name": "music_make", "arguments": {"name": "test: mcp", "songs": ["1011"]}}},
                                 {"jsonrpc": "2.0", "id": 6, "method": "tools/call",
                                  "params": {"name": "music_add", "arguments": {"playlist": "p.GONE", "songs": ["1"]}}},
                                 {"jsonrpc": "2.0", "id": 7, "method": "tools/call",
                                  "params": {"name": "music_add", "arguments": {"songs": ["1"]}}},
                             ]) + "\n")
        replies = {r["id"]: r for r in map(json.loads, mcp.stdout.splitlines())}
        names = {t["name"] for t in replies[2]["result"]["tools"]}
        expect("mcp lists the music tools", replies[1]["result"]["serverInfo"]["name"] == "music"
               and {"music_search", "music_play", "music_add", "music_make", "music_pause"} <= names)
        found = json.loads(replies[3]["result"]["content"][0]["text"])
        expect("mcp searches the catalog", not replies[3]["result"]["isError"]
               and [s["id"] for s in found["songs"]] == ["1002", "1020", "1021"])
        expect("mcp plays catalog songs in order", not replies[4]["result"]["isError"]
               and phone.jobs[-3]["items"] == ["1009", "1010"])
        expect("mcp makes a playlist", not replies[5]["result"]["isError"]
               and json.loads(replies[5]["result"]["content"][0]["text"])["playlist"]["name"] == "test: mcp")
        expect("mcp says a refusal as an error", replies[6]["result"]["isError"]
               and "not_found" in replies[6]["result"]["content"][0]["text"])
        expect("mcp refuses a call without what it needs", replies[7]["result"]["isError"]
               and "missing playlist" in replies[7]["result"]["content"][0]["text"])

        phone.answering = False
        code, text = cli("songs", wait=1)
        expect("no answer to a read is 4", code == 4 and "no answer" in text)
        code, text = cli("pause", wait=1)
        expect("a pause not taken says it is dropped", code == 4 and "dropped after 2 minutes" in text)
        code, text = cli("make", "test: 等", wait=1)
        expect("a write the phone has not done waits", code == 4 and "queued" in text)
        code, text = cli("jobs")
        expect("jobs shows what waits", "make      waiting" in text and "songs     done" in text)
        mode = os.stat(os.path.join(state, "jobs.jsonl")).st_mode & 0o777
        expect("the queue is the person's alone", mode == 0o600)

    print("all ok" if not failed else f"{failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
