#!/usr/bin/env python3
"""Which suites a change needs: wanted.py COVERS "ALL SUITES" "ALWAYS THESE" < changed paths, one a line, seen from the source folder.

COVERS (tests/covers.txt, made by ./publish.sh covers) says for each Swift file which suites run through its code. A suite that runs through
none of the changed files can't end differently, so it is left out. A Swift file that came after the list was measured is run through by
way of the files that name what it declares, so it needs their suites; one that nobody names needs all of them, as do the package, the scripts,
the pictures and the hidden test runner. The first line that comes out is the suites, the second one says why."""
import functools, os, re, sys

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
none = ('CHANGELOG.md', 'docs/', 'server/', 'phone-api/', 'bench/', 'skills-lab/', 'README.md', 'version.env', 'release.sh', 'ship.sh', 'tests/covers.txt',
        'tests/github/README.md', 'tests/github/wanted.py', 'tests/github/covers.py', 'tests/github/gitleaks.toml')

source = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(covers))), 'Sources/CoworkerCode')


@functools.cache
def texts(): return {f: open(os.path.join(source, f), encoding='utf-8').read() for f in os.listdir(source) if f.endswith('.swift')}


@functools.cache
def word(name):
    """What finds the files that name what `name` declares, or None when it declares nothing."""
    # What stands at the start of a line is seen in other files; an extension is found by the names in it.
    text = texts().get(name, ''); names = set(re.findall(r'^(?:@\w+(?:\([^)]*\))? )*(?:\w+ )*(?:struct|class|enum|actor|protocol|typealias|func|let|var) (\w+)', text, re.M))
    for m in re.finditer(r'^(?:\w+ )*extension [^\n]*\{\n(.*?)^\}', text, re.M | re.S):
        names |= set(re.findall(r'^    (?:@\w+(?:\([^)]*\))? )*(?!private)(?:\w+ )*(?:struct|class|enum|func|let|var) (\w+)', m[1], re.M))
    return re.compile(r'\b(?:' + '|'.join(map(re.escape, names)) + r')\b') if names else None


def through(name):
    """The suites of the files that name what `name` declares, by way of other new files too. None: nobody does, or it isn't there."""
    # Each file once. Along every chain of new files it had no end with twenty of them that name each other (31 Dec 2026).
    found, any_, seen, todo = set(), False, {name}, [name]
    while todo:
        w = word(todo.pop())
        if not w: continue
        for f, t in texts().items():
            if f in seen or not w.search(t): continue
            seen.add(f)
            if f in known: found.update(known[f]); any_ = True
            else: todo.append(f)
    return found if any_ else None


need, why = set(always), ''
for p in paths:
    if p.startswith('Sources/CoworkerCode/') and p.endswith('.swift'):
        name = os.path.basename(p)
        if name in known: need.update(known[name]); continue
        # Without any list nothing is known about the others either. A file that is gone is named by nobody that compiles.
        more = through(name) if known else None
        if more is not None: need.update(more); continue
        if known and name not in texts(): continue
        why = f'{name} is not in tests/covers.txt yet'
    elif any(p.startswith(o) for o in own): need.update(next(v for o, v in own.items() if p.startswith(o))); continue
    elif p.startswith(none): continue
    else: why = f'{p} changed'
    need = set(every); break
if not paths: need, why = set(every), 'nothing is known to have changed'
out = [s for s in every if s not in need]
print(' '.join(s for s in every if s in need))
print(f'every suite: {why}' if why else f'left out, for they run through none of the changed code: {" ".join(out)}' if out else 'every suite: the change reaches them all')
