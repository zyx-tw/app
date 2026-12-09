#!/usr/bin/env python3
"""An MCP server behind OAuth, on 127.0.0.1, for checking sign-in without a real service.

Serves the protected-resource and authorization-server metadata, dynamic client registration, an authorize
endpoint that sends the browser straight back with a code (the check fetches the sign-in page without following
it, as a browser that signed in would), a token endpoint, and an MCP endpoint over HTTP that answers only with
the token it gave. Prints its port on the first line.
"""
import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOKEN = "fake-token-for-check"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def base(self):
        return f"http://127.0.0.1:{self.server.server_port}"

    def send(self, code, body=None, headers=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(code)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        if body is not None:
            self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        if url.path.startswith("/.well-known/oauth-protected-resource"):
            self.send(200, {"resource": self.base() + "/mcp", "authorization_servers": [self.base()]})
        elif url.path.startswith("/.well-known/oauth-authorization-server") or url.path.startswith("/.well-known/openid-configuration"):
            self.send(200, {
                "issuer": self.base(), "authorization_endpoint": self.base() + "/authorize",
                "token_endpoint": self.base() + "/token", "registration_endpoint": self.base() + "/register",
                "response_types_supported": ["code"], "grant_types_supported": ["authorization_code", "refresh_token"],
                "code_challenge_methods_supported": ["S256"], "token_endpoint_auth_methods_supported": ["none"],
            })
        elif url.path == "/authorize":
            query = urllib.parse.parse_qs(url.query)
            back = query["redirect_uri"][0] + "?" + urllib.parse.urlencode({"code": "fake-code", "state": query.get("state", [""])[0]})
            self.send(302, None, {"Location": back})
        else:
            self.send(405 if url.path == "/mcp" else 404, {"error": "not here"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length)
        url = urllib.parse.urlparse(self.path)
        if url.path == "/register":
            asked = json.loads(raw or b"{}")
            self.send(201, {"client_id": "fake-client", "redirect_uris": asked.get("redirect_uris", []),
                            "token_endpoint_auth_method": "none", "grant_types": ["authorization_code", "refresh_token"],
                            "response_types": ["code"]})
        elif url.path == "/token":
            self.send(200, {"access_token": TOKEN, "token_type": "Bearer", "expires_in": 3600, "refresh_token": "fake-refresh"})
        elif url.path == "/mcp":
            if self.headers.get("Authorization") != "Bearer " + TOKEN:
                meta = self.base() + "/.well-known/oauth-protected-resource"
                self.send(401, {"error": "unauthorized"}, {"WWW-Authenticate": f'Bearer resource_metadata="{meta}"'})
                return
            call = json.loads(raw or b"{}")
            if "id" not in call:
                self.send(202)
                return
            method = call.get("method")
            if method == "initialize":
                result = {"protocolVersion": call.get("params", {}).get("protocolVersion", "2025-06-18"),
                          "capabilities": {"tools": {}}, "serverInfo": {"name": "fake-oauth", "version": "1.0.0"}}
            elif method == "tools/list":
                result = {"tools": [{"name": "ping", "description": "Answers pong.", "inputSchema": {"type": "object"}}]}
            else:
                result = {}
            self.send(200, {"jsonrpc": "2.0", "id": call["id"], "result": result})
        else:
            self.send(404, {"error": "not here"})


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
