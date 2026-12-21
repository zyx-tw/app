#!/usr/bin/env python3
"""Checks kilo-mcp-share and kilo-mcp-plugin against a made-up home folder."""
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading

here = os.path.dirname(os.path.abspath(__file__))
home = tempfile.mkdtemp(prefix="kilo-mcp-share-")


def put(path, data):
    path = os.path.join(home, path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    json.dump(data, open(path, "w"))


def get(path):
    return json.load(open(os.path.join(home, path)))


class Proxy(http.server.BaseHTTPRequestHandler):
    """Answers every shared server but "down"."""
    def do_POST(self):
        self.rfile.read(int(self.headers["content-length"]))
        if self.headers.get("authorization") != "Bearer t0ken":
            self.send_response(401)
        else:
            self.send_response(404 if "/servers/down/" in self.path else 200)
        self.end_headers()
        self.wfile.write(b"{}")

    def log_message(self, *args):
        pass


proxy = http.server.HTTPServer(("127.0.0.1", 0), Proxy)
threading.Thread(target=proxy.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{proxy.server_port}"


def run(*args, base=BASE):
    env = dict(os.environ, KILO_MCP_HOME=home, KILO_MCP_URL=base, KILO_MCP_TOKEN="t0ken")
    subprocess.run([sys.executable, "-I", os.path.join(here, "kilo-mcp-share"), *args], env=env, check=True,
                   stdout=subprocess.DEVNULL)


put(".config/kilo-mcp/shared.json", {"mcpServers": {
    "blender": {"command": "blender-mcp"},
    "plugin_zyx_utils": {"command": "/x/kilo-mcp-plugin", "args": ["zyx", "utils"]},
    "calendar": {"command": "satchel", "args": ["cal", "mcp"]},
    "down": {"command": "/x/kilo-mcp-plugin", "args": ["down", "down"]},
}})
put(".config/kilo-mcp/share.json", {"personal": ["calendar"], "accounts": ["~/.claude", "~/.claude-a@x", "~/.claude-d@x"]})
put(".mcp.json", {"mcpServers": {"blender": {"type": "http", "url": BASE + "/servers/blender/mcp"}}})
put(".claude/settings.json", {"theme": "dark", "deniedMcpServers": [{"serverName": "mine"}]})
put(".claude-a@x/.claude.json", {"mcpServers": {"calendar": {"type": "stdio", "command": "satchel"}, "Carrel": {"type": "http", "url": "c"}}})
put(".claude-b@x/.claude.json", {"oauthAccount": {}, "mcpServers": {"calendar": {"type": "stdio", "command": "satchel"}}})
put(".claude-c.bak-1218/.claude.json", {})
put(".claude.json", {})

run()
helper = os.path.join(home, ".local/bin/kilo-mcp-share") + " header "
utils = {"type": "http", "url": BASE + "/servers/plugin_zyx_utils/mcp", "headersHelper": helper + "plugin_zyx_utils"}
calendar = {"type": "http", "url": BASE + "/servers/calendar/mcp", "headersHelper": helper + "calendar"}
for path in (".claude-a@x/.claude.json", ".claude-b@x/.claude.json", ".claude.json"):
    servers = get(path)["mcpServers"]
    assert servers["plugin_zyx_utils"] == utils, (path, servers)
    if path != ".claude-b@x/.claude.json":
        assert servers["calendar"] == calendar, (path, servers)  # the stdio entry is replaced
    assert "blender" not in servers, "a server ~/.mcp.json names stays there"
    assert "down" not in servers, "a server that does not answer is left as it was"
assert "calendar" not in get(".claude-b@x/.claude.json")["mcpServers"], "a personal server stays out of another account"
assert get(".claude-a@x/.claude.json")["mcpServers"]["Carrel"] == {"type": "http", "url": "c"}
assert get(".claude-c.bak-1218/.claude.json") == {}, "a backup folder is left alone"
assert get(".claude/settings.json")["deniedMcpServers"] == [{"serverName": "mine"}, {"serverName": "plugin:zyx:utils"}], \
    "the plugin's own copy of a server that does not answer is not denied"
assert get(".claude/settings.json")["theme"] == "dark"

before = os.stat(os.path.join(home, ".claude/settings.json")).st_mtime_ns
run()
assert os.stat(os.path.join(home, ".claude/settings.json")).st_mtime_ns == before, "a second run writes nothing"

put(".claude-d@x/.claude.json", {})
run("--account", os.path.join(home, ".claude-d@x"))
assert get(".claude-d@x/.claude.json")["mcpServers"]["calendar"] == calendar

run("--undo")
assert "plugin_zyx_utils" not in get(".claude-a@x/.claude.json")["mcpServers"]
assert get(".claude/settings.json")["deniedMcpServers"] == [{"serverName": "mine"}], "undo keeps the owner's own"

# kilo-mcp-plugin: the newest user-scope install, its ${CLAUDE_PLUGIN_ROOT} filled in.
for version, when in (("1.0.0", "2026-01-01"), ("2.0.0", "2026-02-01")):
    root = os.path.join(home, f".claude/plugins/cache/m/zyx/{version}")
    put(os.path.relpath(os.path.join(root, ".mcp.json"), home),
        {"mcpServers": {"utils": {"command": "sh", "args": ["-c", "echo $0 $CLAUDE_PLUGIN_ROOT", "${CLAUDE_PLUGIN_ROOT}/x"]}}})
put(".claude/plugins/installed_plugins.json", {"plugins": {"zyx@m": [
    {"scope": "user", "installPath": os.path.join(home, ".claude/plugins/cache/m/zyx/1.0.0"), "lastUpdated": "2026-01-01"},
    {"scope": "user", "installPath": os.path.join(home, ".claude/plugins/cache/m/zyx/2.0.0"), "lastUpdated": "2026-02-01"},
]}})
said = subprocess.run([sys.executable, "-I", os.path.join(here, "kilo-mcp-plugin"), "zyx", "utils"],
                      env=dict(os.environ, HOME=home), capture_output=True, text=True, check=True).stdout.split()
root = os.path.join(home, ".claude/plugins/cache/m/zyx/2.0.0")
assert said == [root + "/x", root], said
missing = subprocess.run([sys.executable, "-I", os.path.join(here, "kilo-mcp-plugin"), "zyx", "nope"],
                         env=dict(os.environ, HOME=home), capture_output=True, text=True)
assert missing.returncode != 0

# kilo-mcp-plugin: a credential secrets.json names comes from kilo-secrets into the server's environment only.
put(".claude/plugins/cache/m/zyx/2.0.0/.mcp.json", {"mcpServers": {
    "utils": {"command": "sh", "args": ["-c", "echo $0 $CLAUDE_PLUGIN_ROOT", "${CLAUDE_PLUGIN_ROOT}/x"]},
    "creds": {"command": "sh", "args": ["-c", "echo id=$CRED_ID secret=$CRED_SECRET"]}}})
fake = os.path.join(home, "fakebin")
os.makedirs(fake, exist_ok=True)
with open(os.path.join(fake, "kilo-secrets"), "w") as f:
    f.write('#!/bin/sh\n[ "$1 $2" = "get cred" ] || exit 1\n[ "$3" = account ] && echo client-1 || echo s3cret\n')
os.chmod(os.path.join(fake, "kilo-secrets"), 0o755)
put(".config/kilo-mcp/secrets.json", {"zyx": {"CRED_ID": ["cred", "account"], "CRED_SECRET": "cred"}})
fenv = dict(os.environ, HOME=home, PATH=fake + os.pathsep + os.environ["PATH"])
said = subprocess.run([sys.executable, "-I", os.path.join(here, "kilo-mcp-plugin"), "zyx", "creds"],
                      env=fenv, capture_output=True, text=True, check=True).stdout.split()
assert said == ["id=client-1", "secret=s3cret"], said
put(".config/kilo-mcp/secrets.json", {"zyx": {"CRED_ID": ["gone", "account"]}})
ran = subprocess.run([sys.executable, "-I", os.path.join(here, "kilo-mcp-plugin"), "zyx", "creds"],
                     env=fenv, capture_output=True, text=True, check=True)
assert ran.stdout.split() == ["id=", "secret="], "a secret it cannot read is left out, the server still starts"
assert "CRED_ID" in ran.stderr and "client-1" not in ran.stderr
os.remove(os.path.join(home, ".config/kilo-mcp/secrets.json"))
said = subprocess.run([sys.executable, "-I", os.path.join(here, "kilo-mcp-share"), "header"],
                      env=dict(os.environ, KILO_MCP_TOKEN="t0ken"), capture_output=True, text=True, check=True).stdout
assert json.loads(said) == {"Authorization": "Bearer t0ken"}

# Nothing changes while the proxy is down.
put(".claude-e@x/.claude.json", {})
run(base="http://127.0.0.1:1")
assert get(".claude-e@x/.claude.json") == {}, "nothing changes while the proxy is down"
proxy.shutdown()
print("kilo-mcp-share: ok")
