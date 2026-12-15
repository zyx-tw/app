#!/usr/bin/env python3
"""Checks scripts/kilo-mail-watch against a fake satchel and a fake kilod socket, by absolute paths in a new
directory: python3 -I scripts/kilo-mail-watch-check.py"""
import datetime, json, os, socket, subprocess, sys, tempfile, threading

here = os.path.dirname(os.path.abspath(__file__))
work = tempfile.mkdtemp(prefix="mail-watch-")
mail, sock, state = work + "/mail.json", work + "/kilo.sock", work + "/state"
gathered = work + "/gathered.json"
fake = work + "/satchel"
open(fake, "w").write(f"#!/bin/sh\ncat {mail}\n")
os.chmod(fake, 0o755)

got, reply = [], {"ok": True}
server = socket.socket(socket.AF_UNIX)
server.bind(sock)
server.listen()
def serve():
    while True:
        c, _ = server.accept()
        got.append(json.loads(c.makefile().readline()))
        c.sendall((json.dumps(reply) + "\n").encode())
        c.close()
threading.Thread(target=serve, daemon=True).start()

def letter(id, places="icloud:INBOX", unread=True):
    return {"id": id, "date": "2026-12-07T00:00:00Z", "from_addr": "someone@example.com", "from_name": "Someone",
            "subject": "Secret plans", "copies": places.count(",") + 1, "places": places, "present": 1, "unread": unread}

def noon(hour=12):
    """A TZ in which it is this hour now, so the daily line does not hang on when the check runs."""
    return f"TST{datetime.datetime.now(datetime.UTC).hour - hour:+d}"

def run(*letters, hour=1):
    open(mail, "w").write(json.dumps(list(letters)))
    before = len(got)
    r = subprocess.run([sys.executable, "-I", here + "/kilo-mail-watch"], capture_output=True, text=True,
                       env={"SATCHEL_BIN": fake, "KILO_SOCKET": sock, "KILO_MAIL_WATCH_STATE": state, "HOME": work,
                            "KILO_GATHERED": gathered, "TZ": noon(hour)})
    return r.returncode, got[before:]

def ids(message):
    """The ids of a notice under each of its headings: the new, and those told before."""
    out = {"new": [], "again": []}
    for item in message["items"]:
        if item.endswith("："):
            under = "again" if "還沒讀" in item else "new"
        else:
            out[under].append(item)
    return out

def later(minutes=31):
    """Time passes: every mail on the list was told that much earlier."""
    kept = json.load(open(state + "/seen.json"))
    for t in kept["told"].values():
        t["at"] -= minutes * 60
    json.dump(kept, open(state + "/seen.json", "w"))

failed = 0
def check(name, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + name)
    failed += not ok

code, told = run(letter("old@x"))
check("the first run only records what is there", code == 0 and told == [])
code, told = run(letter("old@x"), letter("a@x", "icloud:INBOX,outlook:收件匣"), letter("b@x"))
check("new mail in an inbox is told once, as a gathering of ids", code == 0 and len(told) == 1
      and told[0]["gather"] == "mail" and ids(told[0]) == {"new": ["a@x", "b@x"], "again": []} and "新信 2 封" in told[0]["items"][0])
check("with no sender, subject or body", not any(w in json.dumps(told, ensure_ascii=False)
                                                  for w in ("someone@example.com", "Someone", "Secret plans")))
code, told = run(letter("a@x", "icloud:INBOX,outlook:收件匣,winlab:INBOX"), letter("b@x"))
check("a mail that turns up in another mailbox later is not told again", code == 0 and told == [])
code, told = run(letter("r@x", unread=False), letter("j@x", "icloud:Junk"), letter("t@x", "outlook:刪除的郵件"))
check("mail the person read, and mail outside an inbox, is not told", code == 0 and told == [])
code, told = run(letter("j@x", "icloud:INBOX"), letter("r@x", "icloud:INBOX"))
check("junk moved to the inbox is told then; read mail never", code == 0 and [ids(t)["new"] for t in told] == [["j@x"]])
reply = {"ok": False}
code, told = run(letter("c@x"))
check("when home does not take it, the run fails", code != 0 and len(told) == 1)
reply = {"ok": True, "queued": True}
code, told = run(letter("c@x"))
check("and the next run tells it again", code == 0 and [ids(t)["new"] for t in told] == [["c@x"]])
reply = {"ok": True}

# Told again until read. From here on every run lists all the mail there is.
read = [letter(i, unread=False) for i in ("a@x", "b@x", "j@x", "c@x")]
run(*read)
code, told = run(letter("d@x"), letter("e@x"), letter("f@x"))
check("3 new mails are told", [ids(t)["new"] for t in told] == [["d@x", "e@x", "f@x"]])
later(29)
code, told = run(letter("d@x"), letter("e@x"), letter("f@x"))
check("unread for 29 minutes, they are not told again", code == 0 and told == [])
later(2)
gone = letter("f@x", "icloud:INBOX,icloud:Archive")
gone["here"] = "icloud:Archive"
code, told = run(letter("d@x"), letter("e@x", unread=False), gone, letter("g@x"))
check("after 30 minutes the unread one is told again, beside the new one, each under its heading",
      code == 0 and [ids(t) for t in told] == [{"new": ["g@x"], "again": ["d@x"]}])
check("the one read and the one out of the inbox left the list",
      sorted(json.load(open(state + "/seen.json"))["told"]) == ["d@x", "g@x"])
later()
code, told = run(letter("d@x", unread=False), letter("g@x", unread=False))
check("once read, nothing is told again", code == 0 and told == [])

# kilod still holds the notice for a busy home: home has not seen it, so its time has not begun.
run(letter("h@x"))
later()
json.dump({"mail": {"head": "", "from": "mail", "items": ["h@x"]}}, open(gathered, "w"))
code, told = run(letter("h@x"))
check("a mail that waits for a busy home is not told again", code == 0 and told == [])
os.remove(gathered)
code, told = run(letter("h@x"))
check("and its 30 minutes start when home has it", told == [])
later()
code, told = run()
check("a mail satchel does not list now stays on the list", told == [] and "h@x" in json.load(open(state + "/seen.json"))["told"])
reply = {"ok": False}
code, told = run(letter("h@x"))
reply = {"ok": True}
code, told = run(letter("h@x"))
check("told again only counts when home takes it", [ids(t)["again"] for t in told] == [["h@x"]]
      and json.load(open(state + "/seen.json"))["told"]["h@x"]["times"] == 2)
run(letter("h@x", unread=False))

# 25 at once: 20 a notice, oldest first.
many = [letter(f"m{n:02}@x") for n in range(25)]
run(*many[:10]); later(1); run(*many)
later()
code, told = run(*many)
check("at most 20 are told again, the oldest first", len(told) == 1 and len(ids(told[0])["again"]) == 20
      and sorted(ids(told[0])["again"])[:10] == [f"m{n:02}@x" for n in range(10)] == ids(told[0])["again"][:10])
code, told = run(*many)
check("and the rest at the next sync", [ids(t)["again"] for t in told] == [[f"m{n:02}@x" for n in range(20, 25)]])
run(*[letter(m["id"], unread=False) for m in many])

# 3 times in all, then one line a day.
run(letter("n@x"))
times = 1
for _ in range(5):
    later()
    code, told = run(letter("n@x"))
    times += len(told)
check("a mail is told 3 times in all", times == 3)
code, told = run(letter("n@x"), hour=12)
check("then it is in the daily line, as a count and an id, not a gathering", len(told) == 1 and "gather" not in told[0]
      and "有 1 封信" in told[0]["notify_home"] and told[0]["notify_home"].endswith("n@x"))
code, told = run(letter("n@x"), hour=12)
check("which comes once", code == 0 and told == [])

# The state of the older script: a plain list of ids.
json.dump(["old@x", "n@x"], open(state + "/seen.json", "w"))
code, told = run(letter("old@x"), letter("n@x"), letter("p@x"))
check("the old state loads: what it lists is not told, what is new is", code == 0 and [ids(t)["new"] for t in told] == [["p@x"]])
later()
code, told = run(letter("old@x"), letter("n@x"), letter("p@x"))
check("and only mail told since is told again", [ids(t) for t in told] == [{"new": [], "again": ["p@x"]}])
check("no sender, subject or body in any of it", not any(w in json.dumps(got, ensure_ascii=False)
                                                         for w in ("someone@example.com", "Someone", "Secret plans")))
print("kilo-mail-watch-check " + ("passed" if not failed else f"failed {failed}"))
sys.exit(1 if failed else 0)
