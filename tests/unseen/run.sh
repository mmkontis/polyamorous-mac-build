#!/bin/bash
# Runs a test of the app so that nobody working on this Mac notices it: no Dock icon, nothing in the menu bar, no focus
# taken, windows under the desktop's icons, the real pointer and keyboard never touched (quiet.m). It works on a new, empty
# data folder and is ended when it takes longer or holds more memory than it may.
#
#   tests/unseen/run.sh SECONDS MEGABYTES FLAGS...
#   tests/unseen/run.sh 170 2500 --units
#   COWORKER_CODE_SUPPORT=<a copy of the data> tests/unseen/run.sh 170 3000 --switch-end     (it changes that copy)
#
# APP=<path> runs another build than .build/debug/CoworkerCode (its last part has to be CoworkerCode).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ $# -ge 3 ] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
secs=$1; most=$2; shift 2
app=${APP:-$here/../../.build/debug/CoworkerCode}
# macOS loads nothing into an app with the hardened runtime (what build.sh makes): it would run in full view.
sig=$(codesign -dv "$app" 2>&1 | grep '^CodeDirectory')
if [[ $sig == *runtime* ]]; then echo "$app has the hardened runtime, so quiet.m can't be loaded into it. Use a bare build from .build." >&2; exit 2; fi
lib="$here/../../.build/quiet.dylib"
if [ ! -f "$lib" ] || [ "$here/quiet.m" -nt "$lib" ]; then
  clang -dynamiclib -framework AppKit -o "$lib.$$" "$here/quiet.m" && mv "$lib.$$" "$lib" || exit 1
fi
own=
if [ -z "${COWORKER_CODE_SUPPORT:-}" ]; then own=$(mktemp -d "${TMPDIR:-/tmp}/coworker-unseen.XXXXXX") || exit 1; export COWORKER_CODE_SUPPORT=$own; fi
DYLD_INSERT_LIBRARIES=$lib "$app" "$@" & pid=$!
tree() { local p=$1 k; echo "$p"; for k in $(pgrep -P "$p" 2>/dev/null); do tree "$k"; done; }
stop() { local all; all=$(tree "$pid"); kill -TERM $all 2>/dev/null; sleep 1; kill -KILL $all 2>/dev/null; }
# macOS keeps that the menu bar item was hidden: the next ordinary run of the build shows it again.
done_() { [ -n "$own" ] && rm -rf "$own"; defaults delete CoworkerCode "NSStatusItem VisibleCC Item-0" 2>/dev/null; exit "$1"; }
trap 'stop; done_ 143' TERM INT
end=$((SECONDS + secs))
while kill -0 "$pid" 2>/dev/null; do
  mb=$(ps -o rss= -p "$(tree "$pid" | paste -sd, -)" 2>/dev/null | awk '{s+=$1} END {print int(s/1024)}')
  if [ "${mb:-0}" -gt "$most" ]; then echo "Ended: $mb MB is over the limit of $most MB." >&2; stop; done_ 137; fi
  if [ $SECONDS -ge $end ]; then echo "Ended: over $secs seconds." >&2; stop; done_ 142; fi
  sleep 0.5
done
wait "$pid"; done_ $?
