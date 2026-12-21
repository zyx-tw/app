#!/usr/bin/env python3
"""Checks kilo-mcp-proxy's Router and Backend against made-up stdio servers, with plain python3 (no mcp-proxy)."""
import asyncio
import importlib.machinery
import importlib.util
import json
import os
import sys
import tempfile

here = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("kilo_mcp_proxy", os.path.join(here, "kilo-mcp-proxy"))
spec = importlib.util.spec_from_loader(loader.name, loader)
proxy = importlib.util.module_from_spec(spec)
loader.exec_module(proxy)

# A stdio server: "modern" lists 2026-07-28 in server/discover, "legacy" answers it Method not found.
# tools/list answers after a pause that depends on the id, so replies come back out of order; "crash" exits.
FAKE = r'''
import json, os, sys, threading, time
era = sys.argv[1]
lock = threading.Lock()
def say(m):
    with lock:
        sys.stdout.write(json.dumps(m) + "\n"); sys.stdout.flush()
def answer(m):
    if m["method"] == "server/discover":
        if era == "legacy":
            return say({"jsonrpc": "2.0", "id": m["id"], "error": {"code": -32601, "message": "Method not found"}})
        return say({"jsonrpc": "2.0", "id": m["id"], "result": {"supportedVersions": ["2026-07-28"]}})
    if m["method"] == "tools/list":
        time.sleep((m["id"] % 5) / 50)
        return say({"jsonrpc": "2.0", "id": m["id"], "result": {"tools": [], "seen": m["params"]["_meta"]}})
    if m["method"] == "crash":
        os._exit(3)
    if m["method"] == "ask":  # a request from the server before the answer
        say({"jsonrpc": "2.0", "id": "s1", "method": "roots/list"})
        return say({"jsonrpc": "2.0", "id": m["id"], "result": {}})
    say({"jsonrpc": "2.0", "id": m["id"], "error": {"code": -32601, "message": "Method not found"}})
for line in sys.stdin:
    m = json.loads(line)
    if "method" in m and "id" in m:
        threading.Thread(target=answer, args=(m,)).start()
    elif "method" in m:
        with open(sys.argv[2], "a") as out:
            out.write(m["method"] + "\n")
'''

folder = tempfile.mkdtemp(prefix="kilo-mcp-proxy-")
fake = os.path.join(folder, "fake.py")
open(fake, "w").write(FAKE)
heard = os.path.join(folder, "heard")
MODERN = {"io.modelcontextprotocol/protocolVersion": "2026-07-28"}
failures = []


def check(what, ok):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failures.append(what)


def server(era):
    return {"command": sys.executable, "args": ["-I", fake, era, heard]}


class App:
    """mcp-proxy's place: records what reached it and answers 400 as it does without a session."""
    def __init__(self):
        self.seen = []

    async def __call__(self, scope, receive, send):
        body = b""
        while True:
            event = await receive()
            body += event.get("body", b"")
            if not event.get("more_body"):
                break
        self.seen.append((scope["path"], body))
        await send({"type": "http.response.start", "status": 400, "headers": []})
        await send({"type": "http.response.body", "body": b"legacy"})


async def post(router, path, body, version="2026-07-28"):
    scope = {"type": "http", "method": "POST", "path": path,
             "headers": [(b"mcp-protocol-version", version.encode())] if version else []}
    data = body if isinstance(body, bytes) else json.dumps(body).encode()
    chunks = [{"type": "http.request", "body": data[:5], "more_body": True},
              {"type": "http.request", "body": data[5:], "more_body": False}]

    async def receive():
        return chunks.pop(0) if chunks else {"type": "http.disconnect"}
    out = {}

    async def send(event):
        if event["type"] == "http.response.start":
            out["status"] = event["status"]
            out["headers"] = dict(event["headers"])
        else:
            out["body"] = event.get("body", b"")
    await router(scope, receive, send)
    try:
        out["json"] = json.loads(out["body"]) if out["body"] else None
    except ValueError:
        out["json"] = None
    return out


async def main():
    app = App()
    router = proxy.Router(app, {"new": server("modern"), "old": server("legacy")})

    r = await post(router, "/servers/new/mcp", {"jsonrpc": "2.0", "id": "x", "method": "server/discover",
                                                "params": {"_meta": MODERN}})
    check("server/discover reaches a 2026-07-28 server", r["status"] == 200
          and r["json"]["result"]["supportedVersions"] == ["2026-07-28"] and r["json"]["id"] == "x")
    check("the answer is JSON", r["headers"].get(b"content-type") == b"application/json")

    many = await asyncio.gather(*[post(router, "/servers/new/mcp", {"jsonrpc": "2.0", "id": 7, "method": "tools/list",
                                                                     "params": {"_meta": dict(MODERN, n=i)}})
                                  for i in range(30)])
    check("30 clients with one id each get their own answer back",
          all(r["status"] == 200 and r["json"]["id"] == 7 and r["json"]["result"]["seen"]["n"] == i
              for i, r in enumerate(many)))

    r = await post(router, "/servers/new/mcp", {"jsonrpc": "2.0", "method": "notifications/cancelled",
                                                "params": {"_meta": MODERN}})
    await asyncio.sleep(0.2)
    check("a notification is 202 with no body and reaches the server",
          r["status"] == 202 and r["body"] == b"" and "notifications/cancelled" in open(heard).read())

    r = await post(router, "/servers/new/mcp", {"jsonrpc": "2.0", "id": 1, "method": "ask", "params": {"_meta": MODERN}})
    check("a request from the server does not hold the answer", r["status"] == 200 and r["json"]["result"] == {})

    r = await post(router, "/servers/new/mcp", b"{not json")
    check("a body that is no JSON is 400 Parse error", r["status"] == 400 and r["json"]["error"]["code"] == -32700)

    before = len(app.seen)
    r = await post(router, "/servers/new/mcp", {"jsonrpc": "2.0", "id": 1, "method": "initialize"}, version="2025-11-25")
    check("a 2025 request goes to mcp-proxy", r["status"] == 400 and len(app.seen) == before + 1)
    r = await post(router, "/servers/new/mcp", {"jsonrpc": "2.0", "id": 1, "method": "initialize"}, version=None)
    check("a request with no version goes to mcp-proxy", len(app.seen) == before + 2)
    r = await post(router, "/servers/other/mcp", {"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
    check("a server it was not given goes to mcp-proxy", len(app.seen) == before + 3)

    body = {"jsonrpc": "2.0", "id": 4, "method": "server/discover", "params": {"_meta": MODERN}}
    started = []
    make = router.make
    router.make = lambda *a: started.append(a[0]) or make(*a)
    await asyncio.gather(*[post(router, "/servers/old/mcp", body) for _ in range(5)])
    router.make = make
    check("5 requests at once start a server without 2026-07-28 once", started == ["old"])
    r = await post(router, "/servers/old/mcp", body)
    check("a server without 2026-07-28 is left to mcp-proxy, body whole",
          r["status"] == 400 and app.seen[-1] == ("/servers/old/mcp", json.dumps(body).encode()))
    check("and its own connection is stopped", "old" not in router.backends and "old" in router.legacy)

    first = router.backends["new"].proc.pid
    r = await post(router, "/servers/new/mcp", {"jsonrpc": "2.0", "id": 9, "method": "crash", "params": {"_meta": MODERN}})
    check("a server that exits mid-request is 502 with the caller's id",
          r["status"] == 502 and r["json"]["id"] == 9 and r["json"]["error"]["code"] == -32603)
    r = await post(router, "/servers/new/mcp", {"jsonrpc": "2.0", "id": 10, "method": "tools/list", "params": {"_meta": MODERN}})
    check("the next request starts it again", r["status"] == 200 and router.backends["new"].proc.pid != first)

    proxy.IDLE = 0
    backend = router.backends["new"]
    check("an idle connection counts as idle", backend.idle())
    backend.stop()
    await backend.proc.wait()


asyncio.run(main())
if failures:
    sys.exit(f"{len(failures)} failed")
print("all passed")
