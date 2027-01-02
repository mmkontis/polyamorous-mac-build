#!/usr/bin/env python3
"""A stand-in for Google Drive, a tus server, a plain API and an S3 bucket, on this Mac only, that breaks on purpose.

    standin.py PORT FOLDER [breaks]

What arrives is kept in FOLDER. With `breaks`, every fifth request with a body gets a 503, and every seventh is cut off half way
(the half that came is kept, as Google and tus do). With `damage`, Drive's first big file arrives with one bit wrong. GET /log gives the counts.
"""
import base64, hashlib, json, os, re, socketserver, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port, root, breaks = int(sys.argv[1]), sys.argv[2], "breaks" in sys.argv
damage = [False] if "damage" in sys.argv else None
os.makedirs(root, exist_ok=True)
lock, n, log = threading.Lock(), [0], {"requests": 0, "503": 0, "cut": 0, "bytes": 0}
folders, files, sessions = {"root": ("", None)}, [], {}   # Drive: id -> (name, parent); finished; under way (tus too)


def path_of(fid):
    name, parent = folders[fid]
    return (path_of(parent) + "/" if parent and path_of(parent) else "") + name


def put(name, data):
    p = os.path.join(root, name.strip("/"))
    assert os.path.realpath(p).startswith(os.path.realpath(root))
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "wb").write(data)


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a): pass

    def say(self, status, body=b"", **h):
        if isinstance(body, (dict, list)): body = json.dumps(body).encode()
        self.send_response(status)
        for k, v in h.items(): self.send_header(k.replace("_", "-"), str(v))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)

    def no(self, status, body=b"", **h):
        """A no, unless the body was already answered with trouble: two answers to one request would put every later one off by one."""
        if self.body() is not None: self.say(status, body, **h)

    def body(self, keep=None):
        """The body. In trouble: None, answered; `keep` gets the half that came of one cut off."""
        size = int(self.headers.get("Content-Length") or 0)
        with lock:
            log["requests"] += 1
            if size > 1000: n[0] += 1
            k = n[0] if breaks and size > 1000 else 1
        if k % 7 == 0:
            half = self.rfile.read(size // 2)
            if keep: keep(half)
            with lock: log["cut"] += 1
            self.close_connection = True
            self.connection.close()
            return None
        d = bytearray()
        while len(d) < size:                             # as over a line of 40 MB a second
            some = self.rfile.read(min(1 << 20, size - len(d)))
            if not some:                                 # the app is gone: nothing of this one counts
                self.close_connection = True
                return None
            d += some
            if breaks and size > 1 << 20: time.sleep(0.025)
        d = bytes(d)
        if k % 5 == 0:
            with lock: log["503"] += 1
            self.say(503, b"busy")
            return None
        with lock: log["bytes"] += len(d)
        return d

    def handle_one_request(self):
        try: super().handle_one_request()
        except (BrokenPipeError, ConnectionResetError, ValueError, OSError): self.close_connection = True

    def go(self):
        u = urllib.parse.urlsplit(self.path); q = dict(urllib.parse.parse_qsl(u.query)); p = u.path; m = self.command
        if p == "/log": return self.say(200, log)
        if p == "/token":
            f = dict(urllib.parse.parse_qsl(self.body().decode()))
            return self.say(200, {"access_token": "t1", "expires_in": 3600}) if f.get("refresh_token") == "r1" else self.say(400, {"error": "invalid_grant"})
        if p.startswith(("/drive/", "/upload/drive/")): return self.drive(m, p, q)
        if p.startswith("/tus"): return self.tus(m, p)
        if p.startswith("/plain/"):
            if self.headers.get("Authorization") != "Bearer k1": return self.no(401)
            if m == "OPTIONS": return self.say(405)
            d = self.body()
            if d is not None: put("plain/" + urllib.parse.unquote(p[7:]), d); self.say(201)
            return
        self.say(404)

    def drive(self, m, p, q):
        if "s" in q:                                     # a session's own address
            s = sessions.get(q["s"])
            if not s: return self.no(404)
            r = self.headers["Content-Range"]
            g = re.match(r"bytes (\d+)-(\d+)/(\d+)$", r)
            if g:
                at, end = int(g[1]), int(g[2])
                if at != len(s["data"]): return self.no(400, {"error": {"message": f"at {at}, has {len(s['data'])}"}})
                if end + 1 != s["size"] and (end + 1 - at) % 262144: return self.no(400, {"error": {"message": "not in 256 KB"}})
                whole = 262144
                d = self.body(keep=lambda half: s["data"].extend(half[: len(half) // whole * whole]))
                if d is None: return
                with lock:                               # somebody else may have brought it meanwhile
                    if len(s["data"]) == at: s["data"].extend(d)
            else: self.body()
            if len(s["data"]) == s["size"]:
                if damage and s["size"] > 1 << 20 and not damage[0]:
                    damage[0] = True; s["data"][7] ^= 1; log["damaged"] = 1     # once, a big file arrives with one bit wrong
                if not s.get("done"):
                    s["done"] = True
                    files.append(s); put("drive/" + (path_of(s["parent"]) + "/" if path_of(s["parent"]) else "") + s["name"], bytes(s["data"]))
                return self.say(200, {"id": q["s"], "size": str(s["size"]), "md5Checksum": hashlib.md5(s["data"]).hexdigest()})
            return self.say(308, **({"Range": f"bytes=0-{len(s['data']) - 1}"} if s["data"] else {}))
        d = self.body()
        if d is None: return
        if self.headers.get("Authorization") != "Bearer t1": return self.say(401)
        if m == "DELETE":
            i = p.rsplit("/", 1)[-1]
            files[:] = [f for f in files if f is not sessions.get(i)]; sessions.pop(i, None)
            log["deleted"] = log.get("deleted", 0) + 1
            return self.say(204)
        if m == "GET" and p == "/drive/v3/files":
            g = re.match(r"name = '(.*)' and '(.*)' in parents and trashed = false and mimeType (=|!=) ", q["q"])
            name = g[1].replace("\\'", "'").replace("\\\\", "\\")
            if g[3] == "=": return self.say(200, {"files": [{"id": i} for i, f in folders.items() if f == (name, g[2])]})
            return self.say(200, {"files": [{"id": "x", "size": str(f["size"]), "appProperties": f["props"]} for f in files if (f["name"], f["parent"]) == (name, g[2])]})
        if m == "GET": return self.say(200, {"id": "root", "capabilities": {"canAddChildren": True}})
        j = json.loads(d)
        with lock:
            i = f"id{len(folders) + len(sessions)}"
            if p.startswith("/upload"):
                sessions[i] = {"name": j["name"], "parent": j["parents"][0], "props": j["appProperties"], "size": int(self.headers["X-Upload-Content-Length"]), "data": bytearray()}
                return self.say(200, Location=f"http://127.0.0.1:{port}/upload/drive/v3/files?s={i}")
            log["folders"] = log.get("folders", 0) + 1
            folders[i] = (j["name"], j["parents"][0])
        self.say(200, {"id": i})

    def tus(self, m, p):
        t = {"Tus-Resumable": "1.0.0"}
        if m == "OPTIONS": return self.say(204, **t, **{"Tus-Version": "1.0.0", "Tus-Extension": "creation"})
        if m == "POST":
            self.body()
            meta = dict(x.split(" ") for x in self.headers["Upload-Metadata"].split(","))
            with lock:
                i = f"u{len(sessions)}"
                sessions[i] = {"name": base64.b64decode(meta["filename"]).decode(), "size": int(self.headers["Upload-Length"]), "data": bytearray()}
            if sessions[i]["size"] == 0: put("tus/" + sessions[i]["name"], b"")
            return self.say(201, Location=f"/tus/{i}", **t)
        s = sessions.get(p.rsplit("/", 1)[-1])
        if not s: return self.no(404)
        if m == "HEAD": return self.say(200, **t, **{"Upload-Offset": len(s["data"]), "Upload-Length": s["size"]})
        if int(self.headers["Upload-Offset"]) != len(s["data"]): return self.no(409, **t)
        d = self.body(keep=s["data"].extend)
        if d is None: return
        with lock:
            if len(s["data"]) == int(self.headers["Upload-Offset"]): s["data"].extend(d)
        if len(s["data"]) == s["size"]: put("tus/" + s["name"], bytes(s["data"]))
        self.say(204, **t, **{"Upload-Offset": len(s["data"])})

    do_GET = do_PUT = do_POST = do_HEAD = do_PATCH = do_OPTIONS = do_DELETE = go


class Server(ThreadingHTTPServer):
    def server_bind(self):
        """Without looking up the Mac's own name, which takes seconds on some (GitHub's)."""
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "127.0.0.1", port


server = Server(("127.0.0.1", port), H)
print("ready", flush=True)      # it listens from here on
server.serve_forever()
