#!/usr/bin/env python3
"""Which suites a change needs: wanted.py COVERS "ALL SUITES" "ALWAYS THESE" < changed paths, one a line, seen from the source folder.

COVERS (tests/covers.txt, made by ./publish.sh covers) says for each Swift file which suites run through its code. A suite that runs through
none of the changed files can't end differently, so it is left out. What isn't known needs all of them: a Swift file that isn't in the list
yet, the package, the scripts, the pictures, the hidden test runner. The first line that comes out is the suites, the second one says why."""
import os, sys

covers, every, always = sys.argv[1], sys.argv[2].split(), sys.argv[3].split()
paths = [p.strip().strip('"') for p in sys.stdin if p.strip()]
known = {}
if os.path.exists(covers):
    for line in open(covers):
        if line.strip() and not line.startswith('#'):
            name, *suites = line.split()
            known[name] = [s for s in suites if s != '-']
# Folders that belong to one suite, and what no suite reads (it isn't even sent to GitHub, or it is only read).
own = {'tests/agents/': ['scripted', 'codex', 'memory-guard', 'machines'], 'tests/uploads/': ['uploads'], 'tests/machines/': ['machines'], 'tests/triggers/': ['triggers']}
none = ('docs/', 'server/', 'phone-api/', 'bench/', 'skills-lab/', 'README.md', 'version.env', 'release.sh', 'ship.sh', 'tests/covers.txt',
        'tests/github/README.md', 'tests/github/wanted.py', 'tests/github/covers.py', 'tests/github/gitleaks.toml')

need, why = set(always), ''
for p in paths:
    if p.startswith('Sources/CoworkerCode/') and p.endswith('.swift'):
        name = os.path.basename(p)
        if name in known: need.update(known[name]); continue
        why = f'{name} is not in tests/covers.txt yet'
    elif any(p.startswith(o) for o in own): need.update(next(v for o, v in own.items() if p.startswith(o))); continue
    elif p.startswith(none): continue
    else: why = f'{p} changed'
    need = set(every); break
if not paths: need, why = set(every), 'nothing is known to have changed'
out = [s for s in every if s not in need]
print(' '.join(s for s in every if s in need))
print(f'every suite: {why}' if why else f'left out, for they run through none of the changed code: {" ".join(out)}' if out else 'every suite: the change reaches them all')
