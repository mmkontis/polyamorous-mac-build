#!/usr/bin/env python3
"""Makes tests/covers.txt: covers.py PROGRAM FOLDER_WITH_PROFRAW... (./publish.sh covers NAME runs the suites on a program that counts, at GitHub).

One line for each Swift file: its name and the suites that run through its code. What four fifths of them run (the start of the app) counts for
none of them: `units` always runs, and no release goes out that doesn't open. "-" stands for a file that only `units` or no suite reaches."""
import collections, concurrent.futures, glob, json, os, subprocess, sys, tempfile

program, folders = sys.argv[1], sys.argv[2:]
raw = collections.defaultdict(list)
for d in folders:
    for f in glob.glob(d + '/*.profraw'): raw[os.path.basename(f).split('.')[0]].append(f)
if not raw: sys.exit('no counts were found')
ran, files = {}, set()
def count(suite, parts):
    with tempfile.TemporaryDirectory() as t:
        subprocess.run(['xcrun', 'llvm-profdata', 'merge', '-sparse', '-o', t + '/p', *parts], check=True)
        j = json.loads(subprocess.run(['xcrun', 'llvm-cov', 'export', '--skip-expansions', '-instr-profile', t + '/p', program], check=True, capture_output=True).stdout)
    rows = [(os.path.basename(f['filenames'][0]), f['name'], f['count']) for f in j['data'][0]['functions'] if '/Sources/CoworkerCode/' in f['filenames'][0]]
    return suite, {r[0] for r in rows}, {r[:2] for r in rows if r[2] > 0}


with concurrent.futures.ThreadPoolExecutor(3) as pool:
    for suite, names, hit in pool.map(lambda s: count(*s), sorted(raw.items())):
        files |= names; ran[suite] = hit
        print(suite, len(hit), 'functions', file=sys.stderr)
often = collections.Counter(f for hit in ran.values() for f in hit)
start = {f for f, n in often.items() if n >= 0.8 * len(ran)} if len(ran) > 4 else set()
print(f'# Which suites run through the code of which file, measured by ./publish.sh covers (tests/github/covers.py). Not written by hand.')
for name in sorted(files):
    print(name, *([s for s in ran if any(f[0] == name for f in ran[s] - start)] or ['-']))
if os.environ.get('COVERS_KEEP'): json.dump({s: sorted(v) for s, v in ran.items()}, open(os.environ['COVERS_KEEP'], 'w'))
