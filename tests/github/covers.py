#!/usr/bin/env python3
"""Makes tests/covers.txt: covers.py PROGRAM FOLDER_WITH_PROFRAW... (./publish.sh covers NAME runs the suites on a program that counts, at GitHub).

One line for each Swift file: its name and the suites that run through its code. What every suite runs (the start of the app) counts for none
of them: `units` always runs and starts it too. "-" stands for a file that only `units` or no suite reaches."""
import collections, glob, json, os, subprocess, sys, tempfile

program, folders = sys.argv[1], sys.argv[2:]
raw = collections.defaultdict(list)
for d in folders:
    for f in glob.glob(d + '/*.profraw'): raw[os.path.basename(f).split('.')[0]].append(f)
if not raw: sys.exit('no counts were found')
ran, files, where = {}, set(), {}
with tempfile.TemporaryDirectory() as t:
    for suite, parts in sorted(raw.items()):
        subprocess.run(['xcrun', 'llvm-profdata', 'merge', '-sparse', '-o', t + '/p', *parts], check=True)
        j = json.loads(subprocess.run(['xcrun', 'llvm-cov', 'export', '--skip-expansions', '-instr-profile', t + '/p', program], check=True, capture_output=True).stdout)
        ran[suite] = set()
        for f in j['data'][0]['functions']:
            p = f['filenames'][0]
            if '/Sources/CoworkerCode/' not in p: continue
            name = os.path.basename(p); files.add(name)
            if f['count'] > 0: ran[suite].add((name, f['name']))
        print(suite, len(ran[suite]), 'functions', file=sys.stderr)
start = set.intersection(*ran.values()) if len(ran) > 1 else set()
print(f'# Which suites run through the code of which file, measured by ./publish.sh covers (tests/github/covers.py). Not written by hand.')
for name in sorted(files):
    print(name, *([s for s in ran if any(f[0] == name for f in ran[s] - start)] or ['-']))
if os.environ.get('COVERS_KEEP'): json.dump({s: sorted(v) for s, v in ran.items()}, open(os.environ['COVERS_KEEP'], 'w'))
