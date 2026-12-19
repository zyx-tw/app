#!/usr/bin/env python3
"""A stand-in for kilod's phone routes on 127.0.0.1:9878, for the share sheet's outbox check (`-shareCheck YES`).

It answers GET /home, POST /sessions/<id>/files and POST /sessions/<id>/messages as kilod does, and keeps one JSON
line per request in the file named by its first argument: the method, the path, the token, and for an upload its
type and whether its bytes are a JPEG; for a message its words, files and id. Words that start `test: refuse` are
answered 400, as kilod answers a message it will not take.
"""
import json
import sys
import uuid
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG = sys.argv[1]
HOME = "home-check"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, *args):
        pass

    def answer(self, status, body=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def keep(self, entry):
        entry.update(method=self.command, path=self.path, token=self.headers.get("Authorization", ""))
        with open(LOG, "a") as log:
            log.write(json.dumps(entry, ensure_ascii=False) + "\n")

    def do_GET(self):
        self.keep({})
        if self.path == "/home":
            return self.answer(200, {"id": HOME, "name": "Kilo", "status": "Idle", "working": False, "waiting": False, "since": 0})
        self.answer(404)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if self.path == f"/sessions/{HOME}/files":
            self.keep({"type": self.headers.get("Content-Type"), "jpeg": body[:3] == b"\xff\xd8\xff", "size": len(body)})
            return self.answer(200, {"name": f"{uuid.uuid4()}.jpg"})
        if self.path == f"/sessions/{HOME}/messages":
            sent = json.loads(body)
            self.keep({"text": sent.get("text"), "files": sent.get("files"), "id": sent.get("id")})
            if sent.get("text", "").startswith("test: refuse"):
                return self.answer(400)
            return self.answer(200, {})
        self.keep({})
        self.answer(404)


HTTPServer(("127.0.0.1", 9878), Handler).serve_forever()
