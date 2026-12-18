#!/usr/bin/env python3
"""An OAuth MCP server on 127.0.0.1 whose refresh tokens are used once, as Carrel's are (backlog#38).

    fake-mcp-rotating.py [--ttl SECONDS] [--grace SECONDS] [--port N]

A refresh retires the presented refresh token and the access token it came with; within --grace seconds the old
refresh token gets the same answer again, after that `invalid_grant`. /mcp answers only the live access token, and
has one tool, `ping`. Signing in takes a password form (--user, --password) and a consent page whose first
button refuses. GET /state shows counters (no tokens). POST /revoke-all forgets every token, as a server whose
sign-ins were revoked. Prints its port on the first line.
"""
import argparse
import html
import json
import secrets
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

lock = threading.Lock()
state = {"access": {}, "refresh": {}, "replay": {}, "issued": 0, "refreshed": 0, "refused": 0, "calls": 0, "unauthorized": 0}
args = None


def issue():
    access, refresh = "at-" + secrets.token_urlsafe(16), "rt-" + secrets.token_urlsafe(16)
    state["access"][access] = time.time() + args.ttl
    state["refresh"][refresh] = access
    state["issued"] += 1
    return {"access_token": access, "token_type": "Bearer", "expires_in": args.ttl, "refresh_token": refresh, "scope": "mcp"}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def base(self):
        return f"http://127.0.0.1:{self.server.server_port}"

    def send(self, code, body=None, headers=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(code)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        if body is not None:
            self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path.startswith("/.well-known/oauth-protected-resource"):
            self.send(200, {"resource": self.base() + "/mcp", "authorization_servers": [self.base()]})
        elif u.path.startswith("/.well-known/oauth-authorization-server") or u.path.startswith("/.well-known/openid-configuration"):
            self.send(200, {"issuer": self.base(), "authorization_endpoint": self.base() + "/authorize",
                            "token_endpoint": self.base() + "/token", "registration_endpoint": self.base() + "/register",
                            "response_types_supported": ["code"], "grant_types_supported": ["authorization_code", "refresh_token"],
                            "code_challenge_methods_supported": ["S256"], "token_endpoint_auth_methods_supported": ["none"]})
        elif u.path == "/authorize":
            # A sign-in form, then a consent page whose first button says no, as Carrel's does.
            page = (f'<form id="kc-form-login" method="post" action="/login?{html.escape(u.query)}">'
                    '<input name="username"><input name="password" type="password"><input name="credentialId" value=""></form>')
            self.page(page)
        elif u.path == "/state":
            with lock:
                now = time.time()
                self.send(200, {k: v for k, v in state.items() if k not in ("access", "refresh", "replay")}
                          | {"live_access": sum(1 for e in state["access"].values() if e > now), "live_refresh": len(state["refresh"])})
        else:
            self.send(405 if u.path == "/mcp" else 404, {"error": "not here"})

    def page(self, body):
        data = f"<html><body>{body}</body></html>".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def back(self, query, answer):
        q = urllib.parse.parse_qs(query)
        self.send(302, None, {"Location": q["redirect_uri"][0] + "?" + urllib.parse.urlencode({**answer, "state": q.get("state", [""])[0]})})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        u = urllib.parse.urlparse(self.path)
        form = {k: v[0] for k, v in urllib.parse.parse_qs(raw.decode(errors="replace")).items()}
        if u.path == "/login":
            if (form.get("username"), form.get("password")) != (args.user, args.password):
                self.page('<span id="input-error">Invalid username or password.</span>')
                return
            self.page(f'<form method="post" action="/consent?{html.escape(u.query)}"><input type="hidden" name="consent" value="n1">'
                      '<button name="allow" value="no">Deny</button><button name="allow" value="yes">Allow</button></form>')
        elif u.path == "/consent":
            self.back(u.query, {"code": "fake-code"} if form.get("allow") == "yes" else {"error": "access_denied"})
        elif u.path == "/register":
            asked = json.loads(raw or b"{}")
            self.send(201, {"client_id": "fake-client", "redirect_uris": asked.get("redirect_uris", []),
                            "token_endpoint_auth_method": "none", "grant_types": ["authorization_code", "refresh_token"],
                            "response_types": ["code"]})
        elif u.path == "/token":
            with lock:
                if form.get("grant_type") == "authorization_code":
                    self.send(200, issue())
                elif form.get("grant_type") == "refresh_token":
                    rt = form.get("refresh_token", "")
                    seen = state["replay"].get(rt)
                    if seen and seen[0] > time.time():
                        self.send(200, seen[1])
                    elif rt in state["refresh"]:
                        old = state["refresh"].pop(rt)
                        state["access"].pop(old, None)
                        answer = issue()
                        state["replay"][rt] = (time.time() + args.grace, answer)
                        state["refreshed"] += 1
                        self.send(200, answer)
                    else:
                        state["refused"] += 1
                        self.send(400, {"error": "invalid_grant"})
                else:
                    self.send(400, {"error": "unsupported_grant_type"})
        elif u.path == "/revoke-all":
            with lock:
                state["access"].clear(); state["refresh"].clear(); state["replay"].clear()
            self.send(200, {})
        elif u.path == "/mcp":
            token = self.headers.get("Authorization", "").removeprefix("Bearer ")
            with lock:
                ok = state["access"].get(token, 0) > time.time()
                if not ok:
                    state["unauthorized"] += 1
            if not ok:
                self.send(401, {"error": "invalid_token"}, {"WWW-Authenticate": f'Bearer resource_metadata="{self.base()}/.well-known/oauth-protected-resource/mcp"'})
                return
            msg = json.loads(raw or b"{}")
            mid, method = msg.get("id"), msg.get("method")
            if mid is None:
                self.send(202)
                return
            if method == "initialize":
                result = {"protocolVersion": msg["params"].get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}},
                          "serverInfo": {"name": "fake-rotating", "version": "1"}}
            elif method == "tools/list":
                result = {"tools": [{"name": "ping", "description": "Answers pong and a counter.", "inputSchema": {"type": "object", "properties": {}}}]}
            elif method == "tools/call":
                with lock:
                    state["calls"] += 1
                    n = state["calls"]
                result = {"content": [{"type": "text", "text": f"pong {n}"}]}
            else:
                result = {}
            self.send(200, {"jsonrpc": "2.0", "id": mid, "result": result})
        else:
            self.send(404, {"error": "not here"})


def main():
    global args
    p = argparse.ArgumentParser()
    p.add_argument("--ttl", type=int, default=3600)
    p.add_argument("--grace", type=int, default=60)
    p.add_argument("--port", type=int, default=0)
    p.add_argument("--user", default="owner")
    p.add_argument("--password", default="hunter2")
    args = p.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(server.server_port, flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
