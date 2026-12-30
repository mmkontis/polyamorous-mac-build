#!/bin/bash
# Uploads to a stand-in for Drive, a tus server and a plain API on this Mac, all three at once: a folder and a big file, each killed
# half way as in a crash, gone on with, sent a second time (nothing may go twice), and compared byte for byte. The server breaks on purpose.
#   APP=<bare build> tests/uploads/run.sh [drive|tus|plain ...]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); app=${APP:-$here/../../.build/debug/CoworkerCode}; W=$(mktemp -d "${TMPDIR:-/tmp}/coworker-uploads.XXXXXX") || exit 1
servers=(); trap 'kill ${servers[@]:-} 2>/dev/null; rm -rf "$W"' EXIT
F="$W/files/Harbor files"; mkdir -p "$F/φωτογραφίες/2026"
for i in $(seq 1 12); do head -c $((RANDOM * 9 + 1)) /dev/urandom > "$F/note $i.dat"; done
head -c 9437184 /dev/urandom > "$F/φωτογραφίες/2026/it's & sea +1.jpg"; : > "$F/empty.txt"; echo x > "$F/.hidden"
head -c 52428811 /dev/urandom > "$W/files/film.mov"
one() {
  local k=$1 port=$2 D="$W/$1" got; mkdir -p "$D/data" "$D/kept"
  python3 -I "$here/standin.py" "$port" "$D/kept" breaks damage > "$D/server.txt" 2>&1 & local s=$!
  for i in $(seq 1 50); do grep -q ready "$D/server.txt" && break; sleep 0.1; done
  export COWORKER_CODE_SUPPORT="$D/data" COWORKER_DRIVE_BASE="http://127.0.0.1:$port"
  local place=(kind=link "link=http://127.0.0.1:$port/tus" name=T)
  export COWORKER_UPLOAD_SECRET="Bearer k1"
  [ "$k" = plain ] && place=(kind=link "link=http://127.0.0.1:$port/plain/{name}" name=T)
  [ "$k" = drive ] && place=(kind=drive link=root name=T) && export COWORKER_UPLOAD_KEY=c1 COWORKER_UPLOAD_SECRET='{"refresh":"r1","secret":"s1"}'
  go() { perl -e 'alarm shift; exec @ARGV or die' "$1" "$app" --uploads "${@:2}" >> "$D/out.txt" 2>&1; }
  say() { echo "$1 upload over $k: $2"; }
  go 40 connect "${place[@]}" unsaved && say PASS "connects" || say FAIL "connects: $(tail -1 "$D/out.txt")"
  go 60 send "$W/files/film.mov" "$W/files/Harbor files" stop=35; grep -q 'as in a crash' "$D/out.txt" && say PASS "was ended half way" || say FAIL "was not ended half way"
  sent() { curl -s "http://127.0.0.1:$port/log"; }
  go 90 resume && say PASS "went on after it" || say FAIL "went on after it: $(tail -3 "$D/out.txt" | tr '\n' ' ')"
  got=$(diff -r "$W/files" "$D/kept/$k" 2>&1) && say PASS "every byte is there" || say FAIL "every byte is there: $(echo "$got" | head -3 | tr '\n' ' ')"
  local l; l=$(sent); echo "     $k server: $l"
  if [ "$k" = drive ]; then
    local before; before=$(echo "$l" | python3 -c 'import json,sys; print(json.load(sys.stdin)["bytes"])')
    go 60 send "$W/files/film.mov" "$W/files/Harbor files"
    l=$(sent); [ $(( $(echo "$l" | python3 -c 'import json,sys; print(json.load(sys.stdin)["bytes"])') - before )) -lt 20000 ] && say PASS "the same files are not sent twice" || say FAIL "the same files are not sent twice: $l"
    [[ $l == *'"damaged": 1'* && $l == *'"deleted": 1'* ]] && say PASS "a file that arrives damaged is cleared and sent again" || say FAIL "a file that arrives damaged is cleared and sent again: $l"
    [ "$(echo "$l" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("folders"))')" = 3 ] && say PASS "each folder is made once" || say FAIL "each folder is made once: $l"
  fi
  [ -n "${KEEP:-}" ] && cp "$D/out.txt" "$KEEP/uploads-$k.txt"
  kill $s 2>/dev/null
}
n=18990; pids=()
for k in ${@:-drive tus plain}; do n=$((n + 1)); (one "$k" $n > "$W/$k.txt" 2>&1) & pids+=($!); done
wait "${pids[@]}"; cat "$W"/*.txt
! grep -q '^FAIL' "$W"/*.txt && echo "ALL PASS"
