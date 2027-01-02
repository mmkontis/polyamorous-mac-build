"""A scripted stand-in for the model behind `claude` (the Messages API over SSE), so the real Claude Code and the app's
real engine can be tested without an account: `claude_model.py PORT LOG`.

Your last message says what it does, in the words of model.py: [[SAY text]], [[SLOW n]] and [[CALL {"name","args"}]].
Anything else is answered with "OK". Every request is written to LOG, one JSON a line; MODEL_TEXT is how much of each
text it keeps (200). `kept` are the words KEPT-... anywhere in it: a test marks a file with one to see whether it got here.
`mentioned`: Claude Code itself told the model that "the user @-mentioned" something, which `said` leaves out. `pictures`:
how many it was given. `recap`: its instructions said that it goes on with another session's conversation."""
import json
import os
import re
import socketserver
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = open(sys.argv[2], "a", buffering=1)
KEEP = int(os.environ.get("MODEL_TEXT", "200"))
MOVED = ("has moved to another account", "(From Coworker Code: ")  # the app's own words, kept whole: they name what ended or was missed


def texts(m):
    c = m.get("content")
    return [c] if isinstance(c, str) else [b.get("text", "") for b in (c or []) if b.get("type") == "text"]


class Model(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def reply(self, d):
        b = json.dumps(d).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        self.reply({"data": []})

    def event(self, kind, d):
        d["type"] = kind
        self.wfile.write(f"event: {kind}\ndata: {json.dumps(d)}\n\n".encode())
        self.wfile.flush()

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        if "count_tokens" in self.path:
            return self.reply({"input_tokens": 100})
        given = body.get("messages", [])
        script = [(i, m) for i, x in enumerate(given) if x["role"] == "user" for t in texts(x) for m in [re.search(r"\[\[(\w+)(?: (.*))?\]\]", t, re.S)] if m]
        at, m = script[-1] if script else (0, None)
        outs = [b for x in given[at:] if x["role"] == "user" and isinstance(x["content"], list) for b in x["content"] if b.get("type") == "tool_result"]
        LOG.write(json.dumps({"said": [f"{x['role']}: {t[:KEEP if not any(w in t for w in MOVED) else 1500]}" for x in given for t in texts(x) if not t.startswith("<")], "outs": [str(o.get("content"))[:600] for o in outs], "tools": [t.get("name") for t in body.get("tools", [])],
                              "kept": sorted(set(re.findall(r"KEPT-[a-z0-9]+", json.dumps(body)))), "mentioned": "@-mentioned" in json.dumps(body),
                              "pictures": sum(b.get("type") == "image" for x in given if isinstance(x["content"], list) for b in x["content"]), "recap": "You are continuing a conversation" in json.dumps(body.get("system"))}) + "\n")
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("connection", "close")
        self.end_headers()
        try:
            self.answer(body, m.group(1) if m else "", (m.group(2) or "") if m else "", outs)
        except (BrokenPipeError, ConnectionResetError):
            pass
        self.close_connection = True

    def block(self, start, deltas, slow=0):
        self.event("content_block_start", {"index": 0, "content_block": start})
        for d in deltas:
            self.event("content_block_delta", {"index": 0, "delta": d})
            time.sleep(slow)
        self.event("content_block_stop", {"index": 0})

    def say(self, text, slow=0):
        self.block({"type": "text", "text": ""}, [{"type": "text_delta", "text": w} for w in re.findall(r"\S+\s*", text)], slow)
        return "end_turn"

    def call(self, c):
        self.block({"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:12], "name": c["name"], "input": {}},
                   [{"type": "input_json_delta", "partial_json": json.dumps(c.get("args", {}))}])
        return "tool_use"

    def answer(self, body, op, arg, outs):
        self.event("message_start", {"message": {"id": "msg_" + uuid.uuid4().hex[:12], "type": "message", "role": "assistant", "model": body.get("model"), "content": [],
                                                 "stop_reason": None, "stop_sequence": None, "usage": {"input_tokens": 100, "output_tokens": 1}}})
        if op == "SLOW":
            why = self.say(" ".join(f"word{i}" for i in range(int(arg or 60))), 0.25)
        elif op == "CALL" and not outs:
            why = self.call(json.loads(arg))
        elif op == "CALL":
            why = self.say("Tool said: " + str(outs[-1].get("content"))[:400])
        else:
            why = self.say(arg if op == "SAY" else "OK")
        self.event("message_delta", {"delta": {"stop_reason": why, "stop_sequence": None}, "usage": {"output_tokens": 10}})
        self.event("message_stop", {})


class Door(ThreadingHTTPServer):
    """HTTPServer looks up a name for the address between taking the port and listening there. On GitHub's Macs that took 34 s, and whoever
    called meanwhile was turned away (30 Dec 2026)."""
    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


Door(("127.0.0.1", int(sys.argv[1])), Model).serve_forever()
