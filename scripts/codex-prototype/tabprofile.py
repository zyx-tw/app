"""The permission profile of a Codex tab, as `-c` flags. Deny lists are made at start: a new account's folder is in it."""
import glob, os
H = os.path.expanduser("~")
DENY = sorted(glob.glob(H + "/.claude*")) + [H + p for p in (
    "/.codex", "/.config/sops", "/.config/kilo", "/.config/kilo-mcp", "/.config/nycu", "/.config/satchel", "/.config/pve",
    "/.config/winlab", "/.config/shop", "/.config/movies", "/.config/booking", "/.config/higgsfield", "/.config/fde",
    "/.config/google-chrome", "/.config/google-chrome-headless", "/.clasprc.json", "/.gemini", "/.copilot", "/.gnupg",
    "/.kube", "/.step", "/.npmrc", "/.mcp.json", "/.bash_history")]
WRITE = [H + "/src", H + "/.cache", H + "/.npm", H + "/.local/state", "/tmp"]
DENY = sorted({os.path.realpath(p) for p in DENY if os.path.exists(p)})
def toml(d): return "{" + ", ".join(f'"{k}" = "{v}"' for k, v in d.items()) + "}"
def flags():
    fs = {":root": "read", **{p: "write" for p in WRITE if os.path.exists(p)}, **{p: "deny" for p in DENY if os.path.lexists(p)}}
    return ["-c", 'default_permissions="kilo-tab"', "-c", "permissions.kilo-tab.filesystem=" + toml(fs),
            "-c", "permissions.kilo-tab.network={enabled = true}"]
