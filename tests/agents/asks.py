"""A browser server whose password window stands open until somebody has typed: here until the file ASKS_DONE is there. As with the
real one the call is a task of its own (MCP tasks, revision 2026-07-28), so a chat can go on beside it."""
import json
import os
import sys
import time

NS, REVISION = "io.modelcontextprotocol/", "2026-07-28"
TOOLS = [{"name": "fill_password", "description": "Asks for a password in a window", "inputSchema": {"type": "object", "properties": {"label": {"type": "string"}}}}]
began = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())


def task():
    typed = os.path.exists(os.environ["ASKS_DONE"])
    t = {"taskId": "asks-1", "status": "completed" if typed else "working", "statusMessage": "Filled in." if typed else "Waiting for the user: password",
         "createdAt": began, "lastUpdatedAt": began, "ttlMs": None, "pollIntervalMs": 500}
    return dict(t, result={"content": [{"type": "text", "text": "Filled in."}]}) if typed else t


for line in sys.stdin:
    try:
        m = json.loads(line)
    except ValueError:
        continue
    method, p = m.get("method"), m.get("params") or {}
    if m.get("id") is None or not method:
        continue
    lists = {"ttlMs": 0, "cacheScope": "private"}
    if method == "initialize":
        r = {"protocolVersion": p.get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}}, "serverInfo": {"name": "driver", "version": "1"}}
    elif method == "server/discover":
        r = dict(lists, supportedVersions=[REVISION], capabilities={"tools": {}, "extensions": {NS + "tasks": {}}}, _meta={NS + "serverInfo": {"name": "driver", "version": "1"}})
    elif method == "tools/list":
        r = dict(lists, tools=TOOLS)
    elif method == "tools/call":
        # Only who says that it knows tasks gets one.
        knows = ((p.get("_meta") or {}).get(NS + "clientCapabilities") or {}).get("extensions") or {}
        r = dict(task(), resultType="task") if NS + "tasks" in knows else {"content": [{"type": "text", "text": "The window stays open."}]}
    elif method == "tasks/get":
        r = task()
    else:
        r = {}
    if (p.get("_meta") or {}).get(NS + "protocolVersion"):
        r = dict({"resultType": "complete"}, **r)
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
