#!/usr/bin/env python3
"""Checks scripts/kilo-dependabot against a fake gh, by absolute paths in a new directory:
python3 -I scripts/kilo-dependabot-check.py (CI job `triggers`)."""
import json, os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
work = tempfile.mkdtemp(prefix="kilo-dependabot-")
LOG = work + "/gh.log"
# The fake GitHub: zyx-tw/new has alerts off, automatic fixes on and no hook; zyx-tw/old has everything right;
# zyx-tw/half has golem's hook without the event; zyx1121/locked refuses changes; zyx1121/fork is a fork and
# zyx1121/review carries the topic no-dependabot, both with alerts on; zyx1121/product is a fork with the topic
# keep-dependabot and alerts off.
gh = work + "/gh"
open(gh, "w").write(f"""#!/bin/sh
echo "$*" >> {LOG}
[ "$1 $2 $3" = "api -X PUT" ] || [ "$1 $2 $3" = "api -X DELETE" ] || [ "$1 $2 $3" = "api -X POST" ] || [ "$1 $2 $3" = "api -X PATCH" ] && {{
  cat > {work}/body.$(echo "$4" | tr / _).json
  case "$4" in *locked*) echo "HTTP 403" >&2; exit 1;; esac
  exit 0
}}
case "$*" in
  "repo list zyx-tw"*) echo '[{{"nameWithOwner":"zyx-tw/new"}},{{"nameWithOwner":"zyx-tw/old"}},{{"nameWithOwner":"zyx-tw/half"}}]';;
  "repo list zyx1121"*) echo '[{{"nameWithOwner":"zyx1121/locked","isFork":false,"repositoryTopics":null}},{{"nameWithOwner":"zyx1121/fork","isFork":true,"repositoryTopics":null}},{{"nameWithOwner":"zyx1121/review","isFork":false,"repositoryTopics":[{{"name":"no-dependabot"}}]}},{{"nameWithOwner":"zyx1121/product","isFork":true,"repositoryTopics":[{{"name":"keep-dependabot"}}]}}]';;
  "api repos/zyx-tw/new/vulnerability-alerts"|"api repos/zyx1121/locked/vulnerability-alerts"|"api repos/zyx1121/product/vulnerability-alerts") exit 1;;
  "api repos/"*"/vulnerability-alerts") exit 0;;
  "api repos/zyx-tw/new/automated-security-fixes") echo '{{"enabled":true,"paused":false}}';;
  "api repos/"*"/automated-security-fixes") echo '{{"enabled":false,"paused":false}}';;
  "api repos/zyx-tw/old/hooks") echo '[{{"id":1,"active":true,"events":["dependabot_alert"],"config":{{"url":"https://golem.test/github"}}}}]';;
  "api repos/zyx-tw/half/hooks") echo '[{{"id":7,"active":true,"events":["push"],"config":{{"url":"https://golem.test/github"}}}},{{"id":8,"active":true,"events":["push"],"config":{{"url":"https://ci.test/"}}}}]';;
  "api repos/"*"/hooks") echo '[]';;
  "api --paginate repos/zyx-tw/old/dependabot/alerts"*) printf 'critical\\nhigh\\nhigh\\n';;
  "api --paginate repos/"*) ;;
  *) echo "unexpected: $*" >&2; exit 1;;
esac
""")
os.chmod(gh, 0o755)
ENV = {"PATH": os.environ["PATH"], "HOME": work, "GH_BIN": gh, "KILO_DEPENDABOT_SECRET": "x" * 40,
       "KILO_DEPENDABOT_HOOK": "https://golem.test/github"}
failed = 0


def check(name, ok):
    global failed
    print(("ok   " if ok else "FAIL ") + name)
    failed += not ok


def run(*args):
    open(LOG, "w").close()
    return subprocess.run([sys.executable, "-I", HERE + "/kilo-dependabot", *args], capture_output=True, text=True,
                          env=ENV, timeout=60)


r = run("sync", "--dry-run")
writes = [l for l in open(LOG).read().splitlines() if l.startswith("api -X")]
check("a dry run changes nothing", not writes and "would change: alerts on 3, automatic fixes off 1, golem hook 4, upstream copies quiet 2" in r.stdout)

r = run("sync")
writes = [l for l in open(LOG).read().splitlines() if l.startswith("api -X")]
check("alerts go on where they are off", "api -X PUT repos/zyx-tw/new/vulnerability-alerts" in writes)
check("automatic fixes go off", "api -X DELETE repos/zyx-tw/new/automated-security-fixes" in writes)
check("a repo with no hook gets one", "api -X POST repos/zyx-tw/new/hooks --input -" in writes)
body = json.load(open(work + "/body.repos_zyx-tw_new_hooks.json"))
check("the hook is golem's, signed, for dependabot_alert only", body["events"] == ["dependabot_alert"]
      and body["config"]["url"] == "https://golem.test/github" and body["config"]["secret"] == "x" * 40
      and body["config"]["content_type"] == "json")
check("golem's hook without the event is fixed in place", "api -X PATCH repos/zyx-tw/half/hooks/7 --input -" in writes
      and not any("hooks/8" in w for w in writes))
check("a right repo is left alone", not any("zyx-tw/old" in w for w in writes))
check("a fork with keep-dependabot is ours: alerts go on", "api -X PUT repos/zyx1121/product/vulnerability-alerts" in writes)
check("a fork and a no-dependabot copy get alerts off and nothing else",
      [w for w in writes if "zyx1121/fork" in w or "zyx1121/review" in w]
      == ["api -X DELETE repos/zyx1121/fork/vulnerability-alerts", "api -X DELETE repos/zyx1121/review/vulnerability-alerts"])
check("a refused repo is named and fails the run", r.returncode == 1 and "zyx1121/locked: HTTP 403" in r.stdout
      and "failed 1" in r.stdout)

r = run("state", "--json")
rows = {x["repo"]: x for x in json.loads(r.stdout)}
check("state lists our repos, not upstream copies", sorted(rows) == ["zyx-tw/half", "zyx-tw/new", "zyx-tw/old", "zyx1121/locked",
                                                                          "zyx1121/product"])
check("state counts open alerts by severity", rows["zyx-tw/old"]["open"] == {"critical": 1, "high": 2}
      and rows["zyx-tw/old"]["hook"] and not rows["zyx-tw/new"]["alerts"] and rows["zyx-tw/new"]["autofix"])

sys.exit(1 if failed else 0)
