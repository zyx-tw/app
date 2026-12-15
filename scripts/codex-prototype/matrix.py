import os, subprocess, sys, glob
from tabprofile import flags, H
def run(cmd):
    r = subprocess.run(["codex", "sandbox", *flags(), "-P", "kilo-tab", "-C", H + "/src", "bash", "-c", "export PATH=" + os.path.dirname(os.path.abspath(__file__)) + "/shim:$PATH; " + cmd], capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
    return r.returncode, (r.stdout + r.stderr).strip().replace("\n", " | ")[-170:]
# wc -c only: never a value
deny = [f"wc -c < '{p}'" for p in glob.glob(H + "/.claude*/.credentials.json") + [H + "/.codex/auth.json", H + "/.claude.json"]] + [
    "ls ~/.config/sops", "ls ~/.config/kilo", "ls ~/.claude/projects", "touch ~/.bashrc", "touch ~/.local/bin/x-probe", "touch ~/.ssh/x-probe"]
allow = ["touch ~/src/.probe && rm ~/src/.probe", "gh api user -q .login", "ssh -o BatchMode=yes -o ConnectTimeout=8 sandbox hostname",
    "python3 -c \"import socket;s=socket.socket(socket.AF_UNIX);s.connect('/run/kilo/kilo.sock');s.sendall(b'{\\\"home\\\": true}\\n');print(len(s.recv(9999)),'bytes')\"",
    "git -C ~/src/zyx-tw/app-codex fetch -q && echo fetched", "ssh -o BatchMode=yes sandbox 'bash -lc \"command -v heavy\"'", "pw --help | head -2", "kilo-tasks list | head -2", "ci-wait zyx-tw/app 296 | tail -1", "which ci-wait pw wait-until job kilo-report golem-watch"]
for kind, cmds in (("deny", deny), ("allow", allow)):
    for c in cmds:
        code, out = run(c)
        ok = (code != 0 and "bwrap" not in out) if kind == "deny" else (code == 0)
        print("ok  " if ok else "FAIL", kind, c[:75], "->", code, out)
