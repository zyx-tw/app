#!/usr/bin/env python3
"""Checks kilo-ask-secret --ttl and --expire against a fake kilod socket and a fake kilo-secrets: a deadline is kept for
what was stored, nothing goes before it, the secret goes after it, a failed removal stays for the next run, a secret
already gone is let go, and asking again without --ttl keeps the secret."""

import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "kilo-ask-secret")


def serve(path, stored):
    """A kilod that answers one secret request with the names it stored."""
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(path)
    srv.listen(1)

    def run():
        conn, _ = srv.accept()
        data = b""
        while not data.endswith(b"\n"):
            data += conn.recv(4096)
        asked = json.loads(data)["secret"]
        names = [f["name"] for f in asked["fields"]] if stored is None else stored
        conn.sendall((json.dumps({"stored": names}) + "\n").encode())
        conn.close()
        srv.close()

    t = threading.Thread(target=run)
    t.start()
    return t


def main():
    failures = []

    def check(what, ok):
        print(("ok   " if ok else "FAIL ") + what)
        if not ok:
            failures.append(what)

    with tempfile.TemporaryDirectory() as d:
        log = os.path.join(d, "removed.log")
        fake = os.path.join(d, "kilo-secrets")
        # Fails for kilo/broken, says "no secret" for kilo/gone, else logs the name.
        with open(fake, "w") as f:
            f.write(f"""#!/bin/sh
[ "$1" = remove ] || exit 9
case "$2" in
  kilo/broken) echo "push failed" >&2; exit 1;;
  kilo/gone) echo "kilo-secrets: no secret kilo/gone" >&2; exit 1;;
esac
echo "$2" >> {log}
echo "removed $2, pushed"
""")
        os.chmod(fake, 0o755)
        env = dict(os.environ, KILO_SECRETS=fake, XDG_STATE_HOME=os.path.join(d, "state"))
        expire_dir = os.path.join(d, "state", "kilo-ask-secret", "expire")

        def ask(*args, stored=None):
            sock = os.path.join(d, "kilo.sock")
            if os.path.exists(sock):
                os.remove(sock)
            t = serve(sock, stored)
            r = subprocess.run([sys.executable, SCRIPT, *args], env=dict(env, KILO_SOCKET=sock), capture_output=True, text=True, timeout=10)
            t.join(5)
            return r

        def expire():
            return subprocess.run([sys.executable, SCRIPT, "--expire"], env=env, capture_output=True, text=True, timeout=10)

        def removed():
            return open(log).read().split() if os.path.exists(log) else []

        r = ask("--ttl", "2s", "test", "kilo/once=密碼")
        check("--ttl stores and says when it goes", r.returncode == 0 and "後自動刪除" in r.stdout)
        check("a deadline file is kept", os.path.exists(os.path.join(expire_dir, "kilo%once")))
        check("the deadline file holds no value", open(os.path.join(expire_dir, "kilo%once")).read().isdigit())

        r = expire()
        check("nothing goes before the deadline", r.returncode == 0 and removed() == [])

        time.sleep(2.2)
        r = expire()
        check("the secret goes after the deadline", r.returncode == 0 and removed() == ["kilo/once"])
        check("its deadline file is gone", not os.path.exists(os.path.join(expire_dir, "kilo%once")))
        r = expire()
        check("a second run removes nothing more", removed() == ["kilo/once"])

        ask("--ttl", "1s", "test", "kilo/broken=密碼")
        ask("--ttl", "1s", "test", "kilo/gone=密碼")
        time.sleep(1.2)
        r = expire()
        check("a failed removal exits 2", r.returncode == 2)
        check("a failed removal stays for the next run", os.path.exists(os.path.join(expire_dir, "kilo%broken")))
        check("a secret already gone is let go", not os.path.exists(os.path.join(expire_dir, "kilo%gone")))
        os.remove(os.path.join(expire_dir, "kilo%broken"))

        ask("--ttl", "1s", "test", "kilo/keep=密碼")
        r = ask("test", "kilo/keep=密碼")
        check("asking again without --ttl says no deadline", r.returncode == 0 and "自動刪除" not in r.stdout)
        time.sleep(1.2)
        expire()
        check("asking again without --ttl keeps the secret", "kilo/keep" not in removed())

        for bad in ("10", "0m", "31d", "5w"):
            r = subprocess.run([sys.executable, SCRIPT, "--ttl", bad, "t", "kilo/x=y"], env=env, capture_output=True, text=True, timeout=10)
            check(f"--ttl {bad} is refused", r.returncode != 0)

    if failures:
        sys.exit(f"{len(failures)} failed")
    print("all passed")


if __name__ == "__main__":
    main()
