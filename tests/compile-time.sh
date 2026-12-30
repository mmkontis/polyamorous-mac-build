#!/bin/bash
# Times one whole compile of the app (as a release does it), then one file by file, then a small change after that.
set -uo pipefail
cd "$(dirname "$0")/.."; M=$PWD/.build/ct; mkdir -p "$M" .build
N=$(sysctl -n hw.ncpu); echo "CT machine $(sysctl -n machdep.cpu.brand_string), $N cores, $(($(sysctl -n hw.memsize) / 1073741824)) GB"; swiftc --version 2>&1 | head -1
mv Sources/CoworkerCode .build/real; mkdir -p Sources/CoworkerCode
printf 'import SwiftTerm\nimport Sparkle\n@main struct Stub { static func main() { print(1) } }\n' > Sources/CoworkerCode/Stub.swift
s=$SECONDS; swift build -c release 2>&1 | tail -5; echo "CT kits alone (fetch and compile): $((SECONDS - s)) s"
rm -rf Sources/CoworkerCode; mv .build/real Sources/CoworkerCode
P=$(cd .build/release && pwd -P); ls "$P" | head -30
map() { python3 - "$1" Sources/CoworkerCode/*.swift > "$1/map.json" <<'P'
import json,sys,os
o=sys.argv[1]; m={"":{"swift-dependencies":o+"/all.swiftdeps"}}
for f in sys.argv[2:]:
    b=o+"/"+os.path.basename(f)[:-6]; m[f]={"object":b+".o","swift-dependencies":b+".swiftdeps"}
print(json.dumps(m))
P
}
# one NAME OBJECTS SECONDS FLAG...: compiles, says how long, keeps the output in NAME.log and the compiler's own timers in NAME.stats
one() {
  local name=$1 o=$2 max=$3 s=$SECONDS c; shift 3; mkdir -p "$o" "$M/$name.stats"; map "$o"
  perl -e 'alarm shift; exec @ARGV' "$max" swiftc -swift-version 5 -O -g -c -module-name CoworkerCode -parse-as-library -target arm64-apple-macos14.0 -I "$P" -F "$P" \
    -output-file-map "$o/map.json" -stats-output-dir "$M/$name.stats" "$@" Sources/CoworkerCode/*.swift > "$M/$name.log" 2>&1; c=$?
  echo "CT $name: $((SECONDS - s)) s, ended with $c"; [ $c = 0 ] || grep -E 'error|unknown' "$M/$name.log" | head -10 | cut -c1-300
  python3 tests/compile-time.py "$name" "$M/$name.log" "$M/$name.stats"
}
one whole "$M/w" 2100 -whole-module-optimization -num-threads "$N" -Xfrontend -debug-time-function-bodies -Xfrontend -debug-time-expression-type-checking
one files "$M/f" 1500 -enable-batch-mode -incremental -j "$N"
python3 - <<'P'
import re
p="Sources/CoworkerCode/SessionStore.swift"; l=open(p).read().split("\n")
for i in range(len(l)-1):
    if re.match(r"    func \w+\(.*\{$",l[i]) and re.match(r"        (let|guard) ",l[i+1]): l.insert(i+1,"        _ = 7"); print("CT changed the inside of one function, line",i+1); break
open(p,"w").write("\n".join(l))
P
one small-change "$M/f" 900 -enable-batch-mode -incremental -j "$N" -driver-show-incremental
grep -c 'Queuing' "$M/small-change.log" | sed 's/^/CT files queued again: /'
exit 0
