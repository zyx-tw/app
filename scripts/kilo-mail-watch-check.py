#!/usr/bin/env python3
"""Checks scripts/kilo-mail-watch against a fake satchel and a fake kilod socket, by absolute paths in a new
directory: python3 -I scripts/kilo-mail-watch-check.py"""
import json, os, socket, subprocess, sys, tempfile, threading

here = os.path.dirname(os.path.abspath(__file__))
work = tempfile.mkdtemp(prefix="mail-watch-")
mail, sock, state = work + "/mail.json", work + "/kilo.sock", work + "/state"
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

def run(*letters):
    open(mail, "w").write(json.dumps(list(letters)))
    before = len(got)
    r = subprocess.run([sys.executable, "-I", here + "/kilo-mail-watch"], capture_output=True, text=True,
                       env={"SATCHEL_BIN": fake, "KILO_SOCKET": sock, "KILO_MAIL_WATCH_STATE": state, "HOME": work})
    return r.returncode, got[before:]

failed = 0
def check(name, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + name)
    failed += not ok

code, told = run(letter("old@x"))
check("the first run only records what is there", code == 0 and told == [])
code, told = run(letter("old@x"), letter("a@x", "icloud:INBOX,outlook:收件匣"), letter("b@x"))
check("new mail in an inbox is told once, as a gathering of ids", code == 0 and len(told) == 1
      and told[0]["gather"] == "mail" and told[0]["items"] == ["a@x", "b@x"] and "{n}" in told[0]["notify_home"])
check("with no sender, subject or body", not any(w in json.dumps(told, ensure_ascii=False)
                                                  for w in ("someone@example.com", "Someone", "Secret plans")))
code, told = run(letter("a@x", "icloud:INBOX,outlook:收件匣,winlab:INBOX"), letter("b@x"))
check("a mail that turns up in another mailbox later is not told again", code == 0 and told == [])
code, told = run(letter("r@x", unread=False), letter("j@x", "icloud:Junk"), letter("t@x", "outlook:刪除的郵件"))
check("mail the person read, and mail outside an inbox, is not told", code == 0 and told == [])
code, told = run(letter("j@x", "icloud:INBOX"), letter("r@x", "icloud:INBOX"))
check("junk moved to the inbox is told then; read mail never", code == 0 and [t["items"] for t in told] == [["j@x"]])
reply = {"ok": False}
code, told = run(letter("c@x"))
check("when home does not take it, the run fails", code != 0 and len(told) == 1)
reply = {"ok": True, "queued": True}
code, told = run(letter("c@x"))
check("and the next run tells it again", code == 0 and [t["items"] for t in told] == [["c@x"]])
print("kilo-mail-watch-check " + ("passed" if not failed else f"failed {failed}"))
sys.exit(1 if failed else 0)
