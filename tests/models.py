#!/usr/bin/env python3
"""Are the models new chats start on (ModelCatalog.opus, sonnet, fable, haiku in ModelPicker.swift) the newest Claude
Code knows? Claude Code updates by itself, so new chats stayed on Opus 5.5 after it had moved on to 5.6 (25 Dec 2026).
Its answer to `initialize` names them: no account, nothing is sent to a model. ship.sh runs it and only passes on what
it says.   tests/models.py [path to claude]"""
import json, os, re, shutil, subprocess, sys, tempfile, threading

here = os.path.dirname(os.path.abspath(__file__))
source = open(os.path.join(here, "../Sources/CoworkerCode/ModelPicker.swift")).read()
ours = dict(re.findall(r'\b(opus|sonnet|fable|haiku) = "(claude-[a-z0-9-]+)"', source))
local = os.path.expanduser("~/.local/bin/claude")
cli = sys.argv[1] if len(sys.argv) > 1 else local if os.path.exists(local) else shutil.which("claude")
if not cli:
    sys.exit("models: no Claude Code here to ask")


def number(model):
    return [int(n) for n in re.findall(r"-(\d{1,2})(?!\d)", model)]


home = tempfile.mkdtemp(prefix="cc-models-")
with open(home + "/settings.json", "w") as f:
    json.dump({"env": {"ANTHROPIC_BASE_URL": "http://127.0.0.1:9", "ANTHROPIC_API_KEY": "sk-ant-test",
                       "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1"}}, f)
env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "ANTHROPIC"))}
env["CLAUDE_CONFIG_DIR"] = home
p = subprocess.Popen([cli, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                      "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}'], cwd=home, env=env, text=True,
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
stop = threading.Timer(25, p.kill)
stop.start()
theirs = {}
try:
    p.stdin.write(json.dumps({"type": "control_request", "request_id": "m", "request": {"subtype": "initialize", "hooks": None}}) + "\n")
    p.stdin.flush()
    for line in p.stdout:
        try:
            m = json.loads(line)
        except ValueError:
            continue
        if m.get("type") == "control_response":
            for o in (m["response"].get("response") or {}).get("models") or []:
                r = re.match(r"claude-([a-z]+)-", o.get("resolvedModel") or "")
                if r and number(o["resolvedModel"]) > number(theirs.get(r[1], "")):
                    theirs[r[1]] = re.sub(r"\[.*", "", o["resolvedModel"])
            break
finally:
    stop.cancel()
    p.kill()
    p.wait()
    shutil.rmtree(home, ignore_errors=True)

if len(ours) != 4 or "opus" not in theirs:
    sys.exit("models: could not compare (ours %s, Claude Code's %s)" % (ours, theirs))
old = ["%s is %s for Claude Code, %s here" % (k, theirs[k], ours[k]) for k in ours if number(theirs.get(k, "")) > number(ours[k])]
if old:
    sys.exit("models: " + "; ".join(old) + ". Change ModelCatalog in ModelPicker.swift.")
print("models: the newest Claude Code knows (%s)" % ", ".join(ours.values()))
