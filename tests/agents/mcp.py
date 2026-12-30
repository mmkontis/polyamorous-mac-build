"""An MCP server that asks before it acts, the way a computer-use server does ("Allow Codex to use TextEdit?")."""
import json
import sys

PNG = ("iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKCAYAAACNMs+9AAAAFUlEQVR42mP8z8BQz0AEYBxVSF+FABJADveWkH6oAAAAAElFTkSuQmCC")
NONE = {"type": "object", "properties": {}}
ASKS = {
    "use_app": {"message": "Allow the agent to use TextEdit?", "requestedSchema": NONE},
    "pick_color": {"message": "Which color and size?", "requestedSchema": {"type": "object", "required": ["color"], "properties": {
        "color": {"type": "string", "enum": ["red", "blue"], "title": "Color"}, "size": {"type": "integer", "title": "Size"},
        "bold": {"type": "boolean", "title": "Bold", "default": True}}}},
    "open_link": {"mode": "url", "message": "Sign in to continue", "url": "https://example.com/signin", "elicitationId": "e1"},
}
TOOLS = [
    {"name": "use_app", "description": "Use an app on this Mac", "inputSchema": NONE},
    {"name": "pick_color", "description": "Asks for a color and a size", "inputSchema": NONE},
    {"name": "open_link", "description": "Needs a link opened", "inputSchema": NONE},
    {"name": "wipe", "description": "Deletes things", "inputSchema": NONE, "annotations": {"destructiveHint": True, "readOnlyHint": False}},
    {"name": "shot", "description": "Takes a picture of the screen", "inputSchema": NONE, "annotations": {"readOnlyHint": True}},
]
asked = 100


def send(m):
    sys.stdout.write(json.dumps(dict(m, jsonrpc="2.0")) + "\n")
    sys.stdout.flush()


def ask(params):
    global asked
    asked += 1
    send({"id": asked, "method": "elicitation/create", "params": params})
    for line in sys.stdin:
        m = json.loads(line)
        if m.get("id") == asked:
            return m.get("result") or {"error": m.get("error")}


for line in sys.stdin:
    try:
        m = json.loads(line)
    except ValueError:
        continue
    i, method = m.get("id"), m.get("method")
    if method == "initialize":
        send({"id": i, "result": {"protocolVersion": m["params"].get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}}, "serverInfo": {"name": "consent", "version": "1"}}})
    elif method == "tools/list":
        send({"id": i, "result": {"tools": TOOLS}})
    elif method == "tools/call":
        t = m["params"]["name"]
        if t == "shot":
            content = [{"type": "text", "text": "the screen"}, {"type": "image", "data": PNG, "mimeType": "image/png"}]
        else:
            content = [{"type": "text", "text": "RESULT " + json.dumps(ask(ASKS[t]) if t in ASKS else {"did": t})}]
        send({"id": i, "result": {"content": content}})
    elif i is not None:
        send({"id": i, "result": {}})
