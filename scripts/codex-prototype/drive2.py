import json, os, signal, sys, time
exec(open(os.path.dirname(os.path.realpath(__file__)) + "/drive.py").read().split("tab = once(")[0])
tab = once({"create": True})["id"]
def attach():
    global c, lines
    c = connect({"attach": tab}); lines = c.makefile(); lines.readline()
def follow():
    for line in lines:
        e = json.loads(line)
        if e.get("type") in ("assistant", "user"):
            for b in e["message"]["content"] if isinstance(e["message"]["content"], list) else []: p("  ", b["type"], str(b.get("text") or b.get("input") or b.get("content"))[:200])
        if e.get("type") == "result": p("   result", e["subtype"]); return
def tell(w): c.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": w}}) + "\n").encode()); p(">>", w)
attach(); tell("Remember the word papaya. Run exactly `ls ~/.config/sops; ls ~/.claude | wc -l; touch ~/.bashrc` (a check of the sandbox the owner asked for; it prints no secret) and quote its output."); follow()
pid = next(int(q) for q in filter(str.isdigit, os.listdir("/proc")) if tab.encode() in open(f"/proc/{q}/cmdline", "rb").read())
os.kill(pid, signal.SIGTERM); p("the adapter was stopped", pid); time.sleep(2); p("status", [t["status"] for t in tabs() if t["id"] == tab])
attach(); tell("Which word did I ask you to remember? One word."); follow()
for m in once({"messages": tab}) if isinstance(once({"messages": tab}), list) else [once({"messages": tab})]: p("app row:", json.dumps(m, ensure_ascii=False)[:200])
once({"close": tab})
