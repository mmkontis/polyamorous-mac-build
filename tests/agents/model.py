"""A scripted stand-in for the model behind `codex` (the Responses API over SSE), so the real CLI and the app's real
engine can be tested without spending any usage: `model.py PORT LOG`.

Your last message says what it does:
  [[SAY text]]             answers with the text
  [[SLOW n]]               answers with n words, four a second
  [[CALL {"name","ns","args"}]]  calls a tool once, then says what came back
  [[EXEC javascript]]      the same through `exec`, the one tool the GPT-6.1 models reach the others with
  [[THEN a || b || c]]     takes the next step each time it is asked (a goal's turns)
An agent it starts (spawn_agent) does what its message says in the same way. GPT-6.2 Astra is refused, as ChatGPT refuses
a model that no plan offers any more.
Anything else is answered with "OK: ...". Every request is written to LOG, one JSON a line."""
import json
import re
import socketserver
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = open(sys.argv[2], "a", buffering=1)


def texts(item):
    c = item.get("content")
    if isinstance(c, str):
        return c
    # What an agent is given to do comes in a part of its own ("encrypted_content", which it isn't here).
    return "\n".join(x.get("text") or x.get("encrypted_content") or "" for x in (c or []) if isinstance(x, dict))


def asks(item):
    """A message to answer: yours, or the task a parent gives its agent."""
    if item.get("type") == "agent_message":
        return "NEW_TASK" in texts(item)
    return item.get("role") == "user" and not texts(item).startswith("<")


class Model(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_GET(self):
        b = b'{"object":"list","data":[],"models":[]}'
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def event(self, kind, d):
        d["type"] = kind
        self.wfile.write(f"event: {kind}\ndata: {json.dumps(d)}\n\n".encode())
        self.wfile.flush()

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        given = body.get("input", [])
        users = [(i, texts(x)) for i, x in enumerate(given) if asks(x)]
        at, last = users[-1] if users else (0, "")
        outs = [x for x in given[at:] if x.get("type", "").endswith("_output")]
        LOG.write(json.dumps({
            "user": last[:400],
            "said": [f"{x['role']}: {texts(x)[:200]}" for x in given if x.get("role") in ("user", "assistant") and not texts(x).startswith("<")],
            "developer": [texts(x)[:4000] for x in given if x.get("role") == "developer"],
            "outs": [str(o.get("output"))[:600] for o in outs],
            "pictures": sum(c.get("type") == "input_image" for x in given if isinstance(x.get("content"), list) for c in x["content"] if isinstance(c, dict)),
            "model": body.get("model"), "effort": (body.get("reasoning") or {}).get("effort"),
            "tools": [t.get("name") or t.get("type") for t in body.get("tools", [])]
                     + [n for x in given if x.get("type") == "additional_tools" for t in x["tools"] for z in t.get("tools", [])
                        for n in [z.get("name")] + re.findall(r"\n### `(\w+)`", z.get("description", ""))],
        }) + "\n")
        if body.get("model") == "gpt-6.2-astra":
            b = json.dumps({"detail": "The 'gpt-6.2-astra' model is not supported when using Codex with a ChatGPT account."}).encode()
            self.send_response(400)
            self.send_header("content-type", "application/json")
            self.send_header("content-length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
            return
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("connection", "close")
        self.end_headers()
        try:
            self.answer("resp_" + uuid.uuid4().hex[:8], last, outs, users)
        except (BrokenPipeError, ConnectionResetError):
            pass
        self.close_connection = True

    def say(self, text, slow=0):
        mid = "msg_" + uuid.uuid4().hex[:8]
        self.event("response.output_item.added", {"output_index": 0, "item": {"type": "message", "id": mid, "role": "assistant", "content": [], "status": "in_progress"}})
        for w in re.findall(r"\S+\s*", text):
            self.event("response.output_text.delta", {"item_id": mid, "output_index": 0, "content_index": 0, "delta": w})
            time.sleep(slow)
        self.event("response.output_item.done", {"output_index": 0, "item": {"type": "message", "id": mid, "role": "assistant", "status": "completed",
                                                                             "content": [{"type": "output_text", "text": text, "annotations": []}]}})

    def call(self, c):
        it = {"type": "function_call", "id": "fc_" + uuid.uuid4().hex[:8], "call_id": "call_" + uuid.uuid4().hex[:8],
              "name": c["name"], "arguments": json.dumps(c.get("args", {})), "status": "completed"}
        if "input" in c:
            it = {"type": "custom_tool_call", "id": "ctc_" + uuid.uuid4().hex[:8], "call_id": it["call_id"], "name": c["name"], "input": c["input"], "status": "completed"}
        if c.get("ns"):
            it["namespace"] = c["ns"]
        self.event("response.output_item.done", {"output_index": 0, "item": it})

    def answer(self, rid, last, outs, users):
        self.event("response.created", {"response": {"id": rid, "object": "response", "status": "in_progress", "output": []}})
        steps = next((re.search(r"\[\[THEN (.*?)\]\]", t, re.S) for _, t in users if "[[THEN" in t), None)
        m = re.search(r"\[\[(\w+)(?: (.*))?\]\]", last, re.S)
        op, arg = (m.group(1), m.group(2) or "") if m else ("", "")
        if steps:
            parts = [p.strip() for p in steps.group(1).split("||")]
            first = next(i for i, (_, t) in enumerate(users) if "[[THEN" in t)
            self.say(parts[min(len(users) - 1 - first, len(parts) - 1)].replace("(", "<").replace(")", ">"))
        elif op == "SLOW":
            self.say(" ".join(f"word{i}" for i in range(int(arg or 60))), 0.25)
        elif op == "CALL" and not outs:
            self.call(json.loads(arg))
        elif op == "EXEC" and not outs:
            self.call({"name": "exec", "ns": "functions", "input": arg})
        elif op in ("CALL", "EXEC"):
            self.say("Tool said: " + str(outs[-1].get("output"))[:700])
        elif op == "SAY":
            self.say(arg)
        else:
            self.say("OK: " + last[:80])
        self.event("response.completed", {"response": {"id": rid, "object": "response", "status": "completed", "output": [], "usage": {
            "input_tokens": 100, "input_tokens_details": {"cached_tokens": 0}, "output_tokens": 10, "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 110}}})


class Door(ThreadingHTTPServer):
    """HTTPServer looks up a name for the address between taking the port and listening there. On GitHub's Macs that took 34 s, and whoever
    called meanwhile was turned away (30 Dec 2026)."""
    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


Door(("127.0.0.1", int(sys.argv[1])), Model).serve_forever()
