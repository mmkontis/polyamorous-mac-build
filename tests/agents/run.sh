#!/bin/bash
# The app's own engines against the real CLIs, end to end.
#   tests/agents/run.sh codex              the real `codex` with a scripted model behind it (model.py): costs nothing
#   tests/agents/run.sh scripted           the same with the real Claude Code (claude_model.py)
#   tests/agents/run.sh claude h3 [green]  the real Claude Code on signed-in profiles: a few short turns
# AGENTS_ONLY=consent,stop,goal runs only those parts. APP=<path> tests another bare build (a signed one has the app's
# settings and refuses).
# Works on a data folder and Codex homes of its own; nothing of yours is read or written, except that Claude Code
# keeps the transcripts of its test chats in the profile.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
app=${APP:-$here/../../.build/debug/CoworkerCode}
work=$(mktemp -d "${TMPDIR:-/tmp}/coworker-agents.XXXXXX")
pid=
# Codex may still be writing to its home for a moment after it was ended.
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$work" 2>/dev/null || { sleep 2; rm -rf "$work"; }' EXIT
export COWORKER_CODE_SUPPORT="$work/data" AGENTS_MCP="$here/mcp.py"
mkdir -p "$COWORKER_CODE_SUPPORT"
# The model listens before the app starts: a chat's first answer is timed.
listens() { local t=$SECONDS; until nc -z 127.0.0.1 "$port" 2>/dev/null; do [ $((SECONDS - t)) -lt 60 ] || { echo "FAIL  the scripted model doesn't listen"; exit 1; }; sleep 0.1; done; [ $((SECONDS - t)) -lt 3 ] || echo "The scripted model listened after $((SECONDS - t)) s"; }
if [ "${1:-}" = codex ]; then
  port=${PORT:-$((20000 + RANDOM % 20000))}
  python3 "$here/model.py" "$port" "$work/model.jsonl" & pid=$!
  for home in a b; do
    mkdir -p "$work/$home"
    cat > "$work/$home/config.toml" <<TOML
model = "mock-model"
model_provider = "mock"
[model_providers.mock]
name = "Mock"
base_url = "http://127.0.0.1:$port/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
request_max_retries = 1
[mcp_servers.consent]
command = "/usr/bin/python3"
args = ["$here/mcp.py"]
TOML
  done
  listens
  "$app" --agents codex "$work/a" "$work/b" "$work/model.jsonl"
elif [ "${1:-}" = scripted ]; then
  port=${PORT:-$((20000 + RANDOM % 20000))}
  python3 "$here/claude_model.py" "$port" "$work/model.jsonl" & pid=$!
  # A profile of its own, which sends Claude Code to the scripted model instead of an account.
  mkdir -p "$work/c"
  cat > "$work/c/settings.json" <<JSON
{"env": {"ANTHROPIC_BASE_URL": "http://127.0.0.1:$port", "ANTHROPIC_API_KEY": "sk-ant-test", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1"}}
JSON
  listens
  "$app" --agents scripted "$work/c" "$work/model.jsonl"
else
  "$app" --agents "$@"
fi
