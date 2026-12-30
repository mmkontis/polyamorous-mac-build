"""Stands in for `codex` in a look at its slow first answer: passes everything on and writes down when each line went by."""
import json, os, subprocess, sys, threading, time

real, log = os.environ["LOOK_REAL"], os.environ["LOOK_LOG"]
t0 = time.time()
out = open(f"{log}/{int(t0 * 1000)}-{os.getpid()}.txt", "w", buffering=1)
def say(who, line):
    try:
        m = json.loads(line); text = f"{m.get('method', '')} id={m.get('id')} {json.dumps(m.get('params') or m.get('result') or m.get('error'))[:220]}"
    except Exception:
        text = line.strip()[:400]
    out.write(f"{time.time() - t0:7.2f} {who} {text}\n")
say("start", " ".join(a[:80] for a in sys.argv[1:]))
p = subprocess.Popen([real] + sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=dict(os.environ, RUST_LOG="info"))
def pump(src, dst, who):
    for line in src:
        say(who, line)
        if dst is not None:
            dst.write(line); dst.flush()
    if who == ">": dst.close()
for a in ((sys.stdin, p.stdin, ">"), (p.stderr, None, "!")):
    threading.Thread(target=pump, args=a, daemon=True).start()
pump(p.stdout, sys.stdout, "<")
say("end", str(p.wait()))
os._exit(p.returncode or 0)
