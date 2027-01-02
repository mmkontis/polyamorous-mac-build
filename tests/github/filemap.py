"""The list swiftc needs to compile only what changed: filemap.py FOLDER FILE.swift... (build.sh, quick). One object and one list of what it
leans on for each file, all kept in FOLDER."""
import json, os, sys

folder = sys.argv[1]
files = {'': {'swift-dependencies': folder + '/all.swiftdeps'}}
for f in sys.argv[2:]:
    name = folder + '/' + os.path.basename(f)[:-6]
    files[f] = {'object': name + '.o', 'swift-dependencies': name + '.swiftdeps'}
print(json.dumps(files))
