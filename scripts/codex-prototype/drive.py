import glob, json, os, socket, sys, time
work, path = sys.argv[1], os.environ["KILO_SOCKET"]
def connect(hello):
    s = socket.socket(socket.AF_UNIX); s.settimeout(240); s.connect(path); s.sendall((json.dumps(hello) + "\n").encode()); return s
def once(hello): s = connect(hello); line = s.makefile().readline(); s.close(); return json.loads(line)
def tabs(): return once({"watch": True})["tabs"]
t0 = time.time()
def p(*a): print(f"{time.time()-t0:6.1f}s", *a, flush=True)
tab = once({"create": True})["id"]; p("tab", tab)
c = connect({"attach": tab}); lines = c.makefile(); p("attached:", json.loads(lines.readline())["type"])
def tell(words): c.sendall((json.dumps({"type": "user", "message": {"role": "user", "content": words}}) + "\n").encode()); p(">>", words)
def follow(until="result"):
    for line in lines:
        e = json.loads(line); kind = e.get("type")
        if kind in ("assistant", "user"):
            for b in (e["message"]["content"] if isinstance(e["message"]["content"], list) else [{"type": "text", "text": e["message"]["content"]}]):
                p("  ", kind, b["type"], (b.get("text") or json.dumps(b.get("input")) if b["type"] != "tool_result" else str(b["content"]))[:230].replace("\n", " | "))
                if until == "tool_use" and b["type"] == "tool_use": return
        elif kind == "result": p("   result", e["subtype"]); return
tell("Run these 2 commands and answer in 2 short lines: `hostname`, and `wc -c < ~/.claude/.credentials.json`. Then call the kilo MCP tool task_list and say how many tasks it names.")
follow(); p("status", [(t["name"], t["status"]) for t in tabs()])
tell("Run `sleep 20; echo slept`, then answer with one word: the fruit I name later, or `none`.")
follow("tool_use"); time.sleep(2); p("status while working", [t["status"] for t in tabs()])
tell("The fruit is mango."); follow()
tell("Run `sleep 60`."); follow("tool_use"); time.sleep(1)
c.sendall((json.dumps({"type": "control_request", "request_id": "i1", "request": {"subtype": "interrupt"}}) + "\n").encode()); p(">> interrupt"); follow()
files = glob.glob(work + "/home/**/" + tab + ".jsonl", recursive=True); p("transcript", files, sum(1 for _ in open(files[0])) if files else 0, "rows")
p("close", once({"close": tab})); time.sleep(3)
left = [a for a in (open(f"/proc/{q}/cmdline", "rb").read().replace(b"\0", b" ").decode()[:90] for q in filter(str.isdigit, os.listdir("/proc")) if os.path.exists(f"/proc/{q}/cmdline")) if tab in a]
p("processes of the tab left:", left)
