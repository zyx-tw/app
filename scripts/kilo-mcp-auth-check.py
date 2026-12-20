#!/usr/bin/env python3
"""Checks scripts/kilo-mcp-auth against a made-up home with 2 accounts and a dead one, an OAuth MCP server whose
refresh tokens are used once (scripts/fake-mcp-rotating.py), a fake kilod socket and a fake kilo-secrets, by
absolute paths in a new directory: python3 -I scripts/kilo-mcp-auth-check.py (CI job `triggers`)."""
import json, os, socket, subprocess, sys, tempfile, threading, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "kilo-mcp-auth")
work = tempfile.mkdtemp(prefix="kilo-mcp-auth-")
HOME, STATE, SOCK = work + "/home", work + "/state", work + "/kilo.sock"
os.makedirs(HOME)
failures = []


def ok(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        failures.append(what)


# ---- fake kilod ----
heard = []
server = socket.socket(socket.AF_UNIX)
server.bind(SOCK)
server.listen(8)


def serve():
    while True:
        c, _ = server.accept()
        ask = json.loads(c.makefile().readline())
        heard.append(ask)
        c.sendall(b'{"ok": true}\n')
        c.close()


threading.Thread(target=serve, daemon=True).start()

# ---- fake OAuth MCP server with single-use refresh tokens ----
fake = subprocess.Popen([sys.executable, "-I", os.path.join(HERE, "fake-mcp-rotating.py"), "--ttl", "3600", "--grace", "0"],
                        stdout=subprocess.PIPE, text=True)
PORT = int(fake.stdout.readline())
BASE = f"http://127.0.0.1:{PORT}"


def fake_state():
    return json.load(urllib.request.urlopen(BASE + "/state", timeout=5))


def post(path, form):
    data = "&".join(f"{k}={v}" for k, v in form.items()).encode()
    return json.load(urllib.request.urlopen(urllib.request.Request(BASE + path, data), timeout=5))


# ---- fake kilo-secrets: the owner's user name and password ----
SECRETS = work + "/kilo-secrets"
with open(SECRETS, "w") as f:
    f.write("#!/bin/sh\n[ \"$3\" = account ] && echo owner || echo hunter2\n")
os.chmod(SECRETS, 0o755)


KEY = "fake|0123456789abcdef"


def entry(tokens, expires_in):
    return {"serverName": "fake", "serverUrl": BASE + "/mcp", "clientId": "fake-client",
            "redirectUri": "http://localhost:51234/callback", "accessToken": tokens["access_token"],
            "refreshToken": tokens["refresh_token"], "expiresAt": int((time.time() + expires_in) * 1000), "scope": "mcp",
            "discoveryState": {"authorizationServerUrl": BASE, "resourceMetadataUrl": BASE + "/.well-known/oauth-protected-resource/mcp"}}


def account(name, mcp=None, signed_in=True, marked=()):
    folder = f"{HOME}/.claude-{name}"
    os.makedirs(folder)
    creds = {"mcpOAuth": mcp or {}}
    if signed_in:
        creds["claudeAiOauth"] = {"accessToken": f"claude-{name}", "refreshToken": f"claude-rt-{name}"}
    json.dump(creds, open(folder + "/.credentials.json", "w"))
    json.dump({"mcpServers": {"fake": {"type": "http", "url": BASE + "/mcp"}}}, open(folder + "/.claude.json", "w"))
    json.dump({name: {"timestamp": 1} for name in marked}, open(folder + "/mcp-needs-auth-cache.json", "w"))
    return folder


def creds(folder):
    return json.load(open(folder + "/.credentials.json"))


def run(*args, signin=True):
    env = dict(os.environ, KILO_MCP_UNITS="", KILO_MCP_HOME=HOME, KILO_MCP_STATE=STATE, KILO_SOCKET=SOCK, KILO_SECRETS=SECRETS,
               KILO_MCP_SIGNIN=json.dumps({"127.0.0.1": "owner-secret"} if signin else {"nowhere": "x"}))
    out = subprocess.run([sys.executable, "-I", TOOL] + list(args), env=env, capture_output=True, text=True, timeout=120)
    return out.returncode, out.stdout + out.stderr


try:
    first = post("/token", {"grant_type": "authorization_code", "code": "c", "client_id": "fake-client"})
    second = post("/token", {"grant_type": "refresh_token", "refresh_token": first["refresh_token"], "client_id": "fake-client"})
    # A refreshed and holds the live token; B still holds the copy A started from, which the server retired.
    A = account("a@x", {KEY: entry(second, 3000)})
    B = account("b@x", {KEY: entry(first, 1000)}, marked=["fake", "other"])
    dead = account("gone", {}, signed_in=False)

    # 1. sync: B takes A's newer sign-in, loses its needs-auth mark for that server only, keeps its Claude sign-in.
    code, out = run("sync")
    ok(code == 0, f"sync exits 0 ({out.strip()})")
    ok(creds(B)["mcpOAuth"][KEY]["refreshToken"] == second["refresh_token"], "sync: B now holds A's newer refresh token")
    ok(creds(B)["claudeAiOauth"]["refreshToken"] == "claude-rt-b@x", "sync: B's own Claude sign-in is untouched")
    marked = json.load(open(B + "/mcp-needs-auth-cache.json"))
    ok("fake" not in marked and "other" in marked, "sync: only the synced server's needs-auth mark goes")
    ok(creds(dead)["mcpOAuth"] == {}, "sync: a folder with no Claude sign-in is left alone")
    code, out = run("sync")
    ok(out.strip() == "", "sync: a second run changes nothing")

    # 1b. The home conversation's own servers (issue #405): a name only home's file gives takes the sign-in too.
    home_file = f"{HOME}/.config/kilo-mcp/home.json"
    os.makedirs(os.path.dirname(home_file))
    json.dump({"mcpServers": {"Short": {"type": "http", "url": BASE + "/mcp"}}}, open(home_file, "w"))
    code, out = run("sync")
    ok(creds(B)["mcpOAuth"].get("Short|" + KEY.split("|")[1], {}).get("refreshToken") == second["refresh_token"],
       f"sync: a name home's own file gives holds the sign-in in every account ({out.strip()})")
    os.remove(home_file)
    for folder in (A, B):
        data = creds(folder)
        data["mcpOAuth"].pop("Short|" + KEY.split("|")[1], None)
        json.dump(data, open(folder + "/.credentials.json", "w"))

    # 2. check: a sign-in about to expire is refreshed once, and every account gets the new one.
    for folder in (A, B):
        data = creds(folder)
        data["mcpOAuth"][KEY]["expiresAt"] = int((time.time() + 60) * 1000)
        json.dump(data, open(folder + "/.credentials.json", "w"))
    before = fake_state()["refreshed"]
    code, out = run("check")
    ok(code == 0 and "check: fake: refreshed" in out, f"check refreshes a sign-in about to expire ({out.strip()})")
    ok(fake_state()["refreshed"] == before + 1, "check: exactly 1 refresh reached the server")
    a, b = creds(A)["mcpOAuth"][KEY], creds(B)["mcpOAuth"][KEY]
    ok(a["refreshToken"] == b["refreshToken"] != second["refresh_token"], "check: both accounts hold the new refresh token")
    code, out = run("check")
    ok("check: fake: ok" in out and fake_state()["refreshed"] == before + 1, "check: a fresh sign-in is only called, not refreshed")

    # 3. forced expiry: the server forgets every token; check signs in again as the owner, no person involved.
    post("/revoke-all", {})
    for folder in (A, B):
        data = creds(folder)
        data["mcpOAuth"][KEY]["expiresAt"] = int((time.time() - 3600) * 1000)
        json.dump(data, open(folder + "/.credentials.json", "w"))
    heard.clear()
    code, out = run("check")
    ok("check: fake: signed in again" in out, f"check signs in again after the sign-in was revoked ({out.strip()})")
    live = creds(B)["mcpOAuth"][KEY]
    req = urllib.request.Request(BASE + "/mcp", json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                 "params": {"name": "ping", "arguments": {}}}).encode(),
                                 {"Authorization": "Bearer " + live["accessToken"], "Content-Type": "application/json"})
    ok("pong" in urllib.request.urlopen(req, timeout=5).read().decode(), "check: the account's new token works for a tool call")
    ok(heard == [], "check: home hears nothing when kilo fixed it itself, nor of a marked server no account uses")

    # 4. a server kilo may not sign in to: told to home once, not again, and again only after it worked once.
    post("/revoke-all", {})
    code, out = run("check", signin=False)
    ok("owner: fake: signed out" in out, f"check names a server only the owner can fix ({out.strip()})")
    told = [h for h in heard if "notify_home" in h]
    ok(len(told) == 1 and "fake" in told[0]["notify_home"] and told[0]["from"] == "kilo-mcp-auth", "check: home is told once")
    run("check", signin=False)
    ok(len([h for h in heard if "notify_home" in h]) == 1, "check: the second run tells nothing new")
    run("check")  # signs in again: the server works, so a later break is told again
    post("/revoke-all", {})
    run("check", signin=False)
    ok(len([h for h in heard if "notify_home" in h]) == 2, "check: a new break after a fix is told again")

    # 5. one server under 2 names: an account that names it itself (no plugin) gets the same sign-in.
    config = json.load(open(B + "/.claude.json"))
    config["mcpServers"]["Mine"] = {"type": "http", "url": BASE + "/mcp/"}
    json.dump(config, open(B + "/.claude.json", "w"))
    code, out = run("check")
    mine, theirs = creds(B)["mcpOAuth"].get("Mine|0123456789abcdef"), creds(A)["mcpOAuth"][KEY]
    ok(mine is not None and mine["serverName"] == "Mine" and mine["refreshToken"] == theirs["refreshToken"],
       f"sync: a user's own name for the same URL gets the sign-in under its own name ({out.strip()})")
    data = creds(B)
    data["mcpOAuth"]["Mine|0123456789abcdef"]["expiresAt"] = int((time.time() + 60) * 1000)
    data["mcpOAuth"][KEY]["expiresAt"] = int((time.time() + 60) * 1000)
    json.dump(data, open(B + "/.credentials.json", "w"))
    data = creds(A)
    data["mcpOAuth"][KEY]["expiresAt"] = int((time.time() + 60) * 1000)
    json.dump(data, open(A + "/.credentials.json", "w"))
    before = fake_state()["refreshed"]
    run("check")
    keys = [creds(A)["mcpOAuth"][KEY], creds(B)["mcpOAuth"][KEY], creds(B)["mcpOAuth"]["Mine|0123456789abcdef"]]
    ok(fake_state()["refreshed"] == before + 1 and len({k["refreshToken"] for k in keys}) == 1,
       "check: 1 refresh reaches every name and account of the server")

    # 6. nothing secret in any output
    code, out = run("status")
    everything = out + "".join(json.dumps(h) for h in heard)
    ok("at-" not in everything and "rt-" not in everything and "hunter2" not in everything, "no token or password in output")
    ok("fake" in out, f"status lists the server ({out.strip()})")
finally:
    fake.kill()

if failures:
    print(f"{len(failures)} failed")
    sys.exit(1)
print("all passed")
