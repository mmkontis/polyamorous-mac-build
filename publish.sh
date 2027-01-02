#!/bin/bash
# One command for a change to the app: a private copy, its checks, and the release (build, sign, notarize, every suite, upload, commit,
# push, notes). Few lines come out; the rest is in logs. Several chats can use it at once: releases wait for each other, and one release
# takes every change that is handed in by then.
#
#   ./publish.sh new NAME                      a private copy of the source: .build/work/NAME/src (edit there, never here)
#   ./publish.sh build NAME                    GitHub compiles it, errors only; the program comes back to .build/work/NAME/bin. No suites yet
#   ./publish.sh test NAME [SUITE...|all]      runs the suites on that program there (default: those the change needs); names below
#   ./publish.sh go NAME "Title" < notes.txt   hands it in and publishes it: one line in notes.txt for each change users notice. It is
#                                              out before its tests end (after). Run it in the background. DRY=1: everything but the upload, the commit and the push
#   ./publish.sh wait NAME                     goes on watching a release: it runs by itself, whatever happens to the chat that began it
#   ./publish.sh after N|NAME                  waits for the tests of a release that is out and says how they ended: run it after every go
#   ./publish.sh covers NAME                   measures again which suite runs through which file (tests/covers.txt), at GitHub
#   ./publish.sh status                        what is public, what is handed in, what a release is doing
#
# Suites: units window slim tag branch crew drag project-drag move-drag account-drag handoff memory uploads machines triggers scripted
# memory-guard codex. A release runs those that run through the changed code (wanted), and all of them once a day or with FULL=1. It is
# published as soon as it opens and Apple has checked it, and the suites end after that: one that isn't clean is mended in the next release.
# A release is compiled here, only what changed, so that it is out in three or four minutes (30 Dec 2026); ON=github compiles it there. Its suites
# run on GitHub's Macs (tests/github/mac.yml), three of them here, for they need what is on this Mac. The copy there is PUBLIC, so what goes is looked through first (checked).
# HERE=1 before build or test: a private copy is compiled or tested on this Mac, for when GitHub has a line.
# PUBLISH_FROM=<the source folder>: tries a changed copy of this script on it.
# Exit: 0 published (or DRY passed), 1 not published, 2 used wrongly.
set -uo pipefail
export LC_ALL=en_US.UTF-8
SELF=$(cd "$(dirname "$0")" && pwd); T=${PUBLISH_FROM:-$SELF}; W=$T/.build/work; Q=$W/queue; L=$W/release.lock; NOTES=$W/STATE.md; UNSEEN=/private/tmp/claude-501/unseen.lock
HEAVY=$HOME/Projects/HumanlikeAI-worktrees/bin/heavy; LIVE=https://media.humanlike.co/coworker-code; IN=tools/coworker-code
PARTS="README.md Resources Sources tests bench docs phone-api server skills-lab build.sh release.sh ship.sh publish.sh Package.swift Package.resolved"
ALL="units window slim tag branch crew drag project-drag move-drag account-drag handoff memory uploads machines triggers scripted memory-guard codex"
# What needs this Mac: the server's packages, the app's own projects, the memory guard's signed copy.
AWAY=${AWAY_REPO:-mmkontis/polyamorous-mac-build}; NEAR="triggers project-drag memory-guard"
mkdir -p "$Q" "$W/failed"
die() { echo "STOP: $*" >&2; exit "${code:-1}"; }
free() { df -m /System/Volumes/Data | tail -1 | awk '{print $4}'; }
room() { local i; for i in $(seq 1 60); do [ "$(free)" -ge "$1" ] && return 0; sleep 10; done; return 1; }
note() { printf '\n## %s: %s\n' "$(date '+%a %-d %b, %H:%M')" "$1" >> "$NOTES"; shift; local l; for l in "$@"; do echo "- $l" >> "$NOTES"; done; }
named() { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9-]{1,30}$ ]] || { code=2; die "a name is 2 to 31 small letters, digits and dashes"; }; D=$W/$1; }

# --- suites ---------------------------------------------------------------------------------------------------------------------------
# suites BIN SOURCE OUT SUITE...: hidden runs of a finished program. Three rows at once: the first uses the app's own settings and the clipboard,
# so it holds the lock other chats' runs wait for; the others have settings of their own (COWORKER_SETTINGS, tests/unseen/quiet.m).
suites() {
  local bin=$1 C=$2 O=$3; shift 3; local want=" $* " X; X=$(mktemp -d /private/tmp/claude-501/cc-run.XXXXXX) || return 1; mkdir -p "$O"
  cp -c "$bin" "$X/CoworkerCode" || cp "$bin" "$X/CoworkerCode"; [ -d "$(dirname "$bin")/Sparkle.framework" ] && cp -cR "$(dirname "$bin")/Sparkle.framework" "$X/"
  ln -s "$C/Resources" "$X/Resources"
  # The memory guard's own part needs the app as one that answers for itself: from a chat's shell two of its checks can't pass.
  mkdir "$X/alone"; [ -f "$W/rel73/bin/alone/CoworkerCode" ] && cp "$W/rel73/bin/alone/CoworkerCode" "$X/alone/"
  printf '#!/bin/bash\nAPP=%q exec %q 900 3000 "$@"\n' "$X/CoworkerCode" "$C/tests/unseen/run.sh" > "$X/hidden.sh"
  printf '#!/bin/bash\nAPP=%q exec %q 400 3000 "$@"\n' "$X/alone/CoworkerCode" "$C/tests/unseen/run.sh" > "$X/hidden-alone.sh"; chmod +x "$X"/*.sh
  one() { local n=$1 s=$SECONDS rc; shift; case "$want" in *" $n "*) ;; *) return 0;; esac; room 400
    (cd "$C" && LLVM_PROFILE_FILE=${COVERS:+$O/prof/$n.%m.profraw} APP=${RUN:-$X/CoworkerCode} HIDDEN=$X/hidden.sh COWORKER_SETTINGS=${ROW:+cc-test-$$-$n} nice -n 5 "$@") > "$O/$n.txt" 2>&1; rc=$?
    [ -n "$ROW" ] && defaults delete "cc-test-$$-$n" >/dev/null 2>&1
    echo "$(date +%T) $n exit $rc in $((SECONDS - s)) s: $(grep -c '^PASS' "$O/$n.txt") pass, $(grep -c '^FAIL' "$O/$n.txt") fail" >> "$O/suites.log"; }
  local U=tests/unseen/run.sh K="-ApplePersistenceIgnoreState YES -NSTreatUnknownArgumentsAsOpen NO"
  ( ROW=; for n in units window slim tag project-drag; do case "$want" in *" $n "*) hold=1;; esac; done; [ -n "${hold:-}" ] || exit 0
    until mkdir $UNSEEN 2>/dev/null; do sleep 0.3; done; trap 'rmdir $UNSEEN' EXIT; trap 'exit 143' TERM INT
    one units $U 900 3000 --units; one window $U 900 3500 --window-test; one slim $U 700 3000 --slim-test $K; one tag $U 200 3000 --tag-test
    # It counts on what the app's own settings hold: with new ones the projects can't be dragged.
    P=$X/projects; mkdir "$P"; cp "$HOME/Library/Application Support/Coworker Code/workspaces.json" "$P/"
    COWORKER_CODE_SUPPORT=$P one project-drag $U 60 3000 --rail-project-drag-test $K ) & local a=$!
  ( ROW=b; RUN=$X/hidden.sh AGENTS_NOT=${GITHUB_ACTIONS:+memory} one scripted tests/agents/run.sh scripted
    AGENTS_ONLY=memory RUN=$X/hidden-alone.sh one memory-guard tests/agents/run.sh scripted
    RUN=$X/hidden.sh one codex tests/agents/run.sh codex ) & local b=$!
  ( ROW=c; MOST=400 one triggers tests/triggers/run.sh; one handoff $U 300 2500 --handofftest offline; one memory $U 300 3000 --memory-test; one uploads tests/uploads/run.sh
    one branch $U 200 3000 --branch-test; one crew $U 90 3000 --crew-test $K; one drag $U 60 3000 --rail-drag-test $K
    one move-drag $U 60 3000 --move-drag-test $K; one account-drag $U 90 3000 --move-drag-test accounts $K; one machines tests/machines/run.sh ) & local c=$!
  wait $a $b $c; rm -rf "${X:?}"
}
# The seven memory guard checks inside `scripted` are those of the suite memory-guard, which runs on this Mac in every release and has to be clean
# there: from a chat's shell they say nothing about the app. On GitHub's Macs with 7 GB neither, so they are left out there (AGENTS_NOT).
clean() {  # clean OUT SUITE
  local f=$1/$2.txt b; [ -s "$f" ] || return 1; b=$(grep '^FAIL' "$f"); grep -q '^PASS' "$f" || return 1; grep -qE '^Ended:|Segmentation|Fatal error' "$f" && return 1
  [ "$2" = scripted ] && b=$(grep -v '^FAIL  memory guard: ' <<<"$b"); [ -z "$b" ]
}
bad() { local o=$1 n r=; shift; for n in "$@"; do clean "$o" "$n" || r="$r $n"; done; echo $r; }
# wanted SOURCE < changed paths: the suites a change needs goes into $need, why into $why (tests/github/wanted.py). Once in twenty hours, and with
# FULL=1, a release runs all of them: what the list of tests/covers.txt doesn't know any more is found then.
wanted() {
  local v last; last=$(cat "$W/every-suite" 2>/dev/null); need=$ALL; full=
  if [ -n "${FULL:-}" ]; then why="every suite: asked for"; cat >/dev/null; return; fi
  if [ "${2:-}" = release ] && [ $(($(date +%s) - ${last:-0})) -gt 72000 ]; then why="every suite: once a day"; full=1; cat >/dev/null; return; fi
  v=$(python3 -I "$1/tests/github/wanted.py" "$1/tests/covers.txt" "$ALL" "units $NEAR") || { why="every suite: the choice failed"; return; }
  need=$(head -1 <<<"$v"); why=$(tail -1 <<<"$v")
  # What an earlier release left broken runs until it is clean, whatever this change is about.
  [ "${2:-}" = release ] && [ -s "$W/not-clean" ] && { last=$(cat "$W/not-clean"); why="$why; but once more, not clean last time: $last"; need=$(for v in $ALL; do case " $need $last " in (*" $v "*) echo "$v";; esac; done | xargs); }
  return 0
}
passed() { local n t=0; for n in $ALL; do [ -f "$1/$n.txt" ] && t=$((t + $(grep -c '^PASS' "$1/$n.txt"))); done; echo $t; }

# The trigger checks run the real server's code: linked beside the copy, from a checkout that has its packages.
server() {
  local d n; for d in "$T/../.." "$HOME/Projects/HumanlikeAI/.claude/worktrees/integration-catalog-0c5556" "$HOME/Projects/HumanlikeAI"; do
    [ -d "$d/Humanlike-node/node_modules" ] && { for n in Humanlike-next Humanlike-node; do ln -sfn "$(cd "$d/$n" && pwd)" "$1/$n"; done; return; }; done
}

# --- a private copy -------------------------------------------------------------------------------------------------------------------
new() {
  named "$1"; [ -e "$D" ] && die "$D is there already: take another name"
  room 600 || die "too little disk is free: $(free) MB"
  local t=$W/.new.$$ x; mkdir -p "$t" "$D/base" "$D/results" "$D/obj" "$D/bin"
  # What is committed, not what a release may be changing here at this moment.
  git -C "$T/../.." archive HEAD $IN | tar -x -C "$t" || die "the source could not be read"
  for x in $PARTS; do [ -e "$t/$IN/$x" ] && mv "$t/$IN/$x" "$D/base/"; done; rm -rf "${t:?}"; cp -cR "$D/base" "$D/src"
  server "$W"
  note "$1 begun, private copy .build/work/$1 (publish.sh)" "On the source of $(git -C "$T" log -1 --format=%h)."
  echo "Edit in $D/src, then: ./publish.sh build $1"
}
build() {
  named "$1"; [ -d "$D/src" ] || die "there is no copy $1"; local P=$T/.build/out/Products/Debug s=$SECONDS c; mkdir -p "$D/obj" "$D/bin"; cd "$D/src" || exit 1
  python3 -I - "$D/obj" Sources/CoworkerCode/*.swift > "$D/obj/map.json" <<'P'
import json,sys,os
o=sys.argv[1]; m={"":{"swift-dependencies":o+"/all.swiftdeps"}}
for f in sys.argv[2:]:
    b=o+"/"+os.path.basename(f)[:-6]; m[f]={"object":b+".o","swift-dependencies":b+".swiftdeps"}
print(json.dumps(m))
P
  nice -n 10 swiftc -swift-version 5 -Onone -enable-batch-mode -incremental -j 8 -output-file-map "$D/obj/map.json" -module-name CoworkerCode -parse-as-library -target arm64-apple-macos14.0 -D DEBUG -enable-testing \
    -I "$P" -F "$P" -emit-executable -o "$D/bin/CoworkerCode" Sources/CoworkerCode/*.swift "$P/SwiftTerm.o" -framework Sparkle -Xlinker -rpath -Xlinker "$P" -Xlinker -rpath -Xlinker @loader_path > "$D/build.log" 2>&1; c=$?
  [ $c = 0 ] && vtool -set-build-version macos 14.0 14.0 -replace -output "$D/bin/CoworkerCode" "$D/bin/CoworkerCode" 2>/dev/null; [ $c = 0 ] && codesign -f -s - "$D/bin/CoworkerCode" 2>/dev/null
  echo "build $([ $c = 0 ] && echo fine || echo FAILED) in $((SECONDS - s)) s"; [ $c = 0 ] || { grep -E "error:|ld: |Undefined" "$D/build.log" | sort -u | cut -c1-300 | head -20; exit 1; }
}
try() {
  named "$1"; shift; [ -x "$D/bin/CoworkerCode" ] || die "build it first"; [ $# -gt 0 ] || set -- units; local n b
  for n in "$@"; do case " $ALL " in *" $n "*) ;; *) code=2; die "there is no suite $n";; esac; done
  mkdir -p "$D/src/.build"; (for n in "$@"; do rm -f "$D/results/$n.txt"; done); suites "$D/bin/CoworkerCode" "$D/src" "$D/results" "$@"; b=$(bad "$D/results" "$@")
  echo "$(passed "$D/results") checks passed"; [ -z "$b" ] && exit 0; echo "not clean: $b"; for n in $b; do grep -hE '^FAIL|^Ended|Fatal' "$D/results/$n.txt" | cut -c1-400 | head -8; done; exit 1
}

# --- on GitHub ------------------------------------------------------------------------------------------------------------------------
# sent SOURCE OUT BRANCH WORDS: puts SOURCE there and says which run came of it ($run). 1 and 2 as for away.
no() { echo "GitHub: $1" | tee "$o/away.why"; [ -n "$run" ] && gh run cancel "$run" -R "$AWAY" >/dev/null 2>&1; run=; return 2; }
sent() {
  local src=$1 o=$2 branch=$3 v c; run=; : > "$o/away.why"
  G() { GIT_DIR=$W/away.git GIT_WORK_TREE=$src GIT_INDEX_FILE=$o/away.index GIT_AUTHOR_NAME=mmkontis GIT_COMMITTER_NAME=mmkontis \
    GIT_AUTHOR_EMAIL=62627486+mmkontis@users.noreply.github.com GIT_COMMITTER_EMAIL=62627486+mmkontis@users.noreply.github.com git -C "$src" "$@"; }
  command -v gh >/dev/null || { no "the gh command is missing"; return 2; }
  [ -d "$W/away.git" ] || git init -q --bare "$W/away.git" || { no "no folder for its copy"; return 2; }
  # Only what the build and its suites need, named one by one: a new folder stays at home until somebody adds it here.
  printf '/*\n!/Sources/\n!/Resources/\n!/tests/\n!/Package.swift\n!/Package.resolved\n!/build.sh\n!/publish.sh\n!/.github/\n/tests/triggers/\n.DS_Store\n.env*\n' > "$W/away.git/info/exclude"
  mkdir -p "$src/.github/workflows"; cp "$src/tests/github/mac.yml" "$src/.github/workflows/mac.yml"; cp "$src/tests/github/README.md" "$src/.github/README.md"
  { echo "XCODE=$(xcodebuild -version | awk 'NR==1{print $2}')"; echo "CLAUDE=$("$HOME/.local/bin/claude" --version | awk '{print $1}')"; echo "CODEX=$(codex --version | awk '{print $2}')"; } > "$src/.github/versions.env"
  rm -f "$o/away.index"; G add -A . 2> "$o/away.log" && v=$(G write-tree) && c=$(G commit-tree "$v" -m "Polyamorous for Mac: $branch $4") && echo "$c" > "$o/away.commit" || { no "its copy could not be made"; return 2; }
  checked "$v" "$src" "$o" || return 1
  G push -q --force "https://github.com/$AWAY.git" "$c:refs/heads/$branch" 2>> "$o/away.log" || { no "the source could not be sent ($(tail -1 "$o/away.log" | cut -c1-160))"; return 2; }
  for v in $(seq 1 30); do run=$(gh run list -R "$AWAY" --commit "$c" --json databaseId -q '.[0].databaseId' 2>/dev/null); [ -n "$run" ] && break; sleep 3; done
  [ -n "$run" ] || { no "nothing began"; return 2; }
}
# away SOURCE OUT BRANCH [WORDS]: hands SOURCE to GitHub and waits for the program (WORDS: see tests/github/mac.yml). 0: it is in OUT/away, and its suites go on in run $run;
# 1: it can't go like this, by a mistake in the code or something private in it (OUT/away.why); 2: GitHub can't just now (also there).
run=
away() {
  local src=$1 o=$2 branch=$3 c= s=$SECONDS st= end= steps= job= seen=$SECONDS why= again=0 v; run=
  sent "$src" "$o" "$branch" "${4:-}" || return $?
  echo "GitHub compiles it: https://github.com/$AWAY/actions/runs/$run"
  while :; do
    v=$(gh api "repos/$AWAY/actions/runs/$run/jobs" --jq '.jobs[]|select(.name=="Build")|[.status,(.conclusion//"-"),(.steps|length),.id]|@tsv' 2>/dev/null)
    [ -n "$v" ] && { read -r st end steps job <<<"$v"; seen=$SECONDS; }
    if [ "$st" = completed ]; then
      # Dropped unbegun because no Mac was free for 15 minutes: asked for again. What it refuses for another reason stays refused.
      why=; [ "$steps" = 0 ] && why=$(gh api "repos/$AWAY/check-runs/$job/annotations" --jq '[.[].message]|join(" ")' 2>/dev/null)
      [[ "$why" == *"not acquired"* ]] && [ $again -lt 5 ] || break
      again=$((again + 1)); st=; echo "GitHub had no free Mac: asked again"; gh run rerun "$run" -R "$AWAY" >/dev/null 2>&1; sleep 20; continue
    fi
    [ $((SECONDS - seen)) -gt 600 ] && { no "it can't be reached any more"; return 2; }
    [ "$st" != in_progress ] && [ $((SECONDS - s)) -gt 5400 ] && { no "no Mac was free for an hour and a half"; return 2; }
    [ $((SECONDS - s)) -gt 10800 ] && { no "it takes too long"; return 2; }
    sleep 10
  done
  if [ "$end" != success ]; then
    # Never begun: the account may not run anything there (its budget), and it says so in a note on the job.
    [ "$steps" = 0 ] && { no "$(cut -c1-200 <<<"${why:-it refused the job}" | sed 's/\.$//')"; return 2; }
    gh run view -R "$AWAY" --job "$job" --log > "$o/away-build.log" 2>/dev/null
    grep -oE '[^/ ]+\.swift:[0-9]+:[0-9]+: .{0,12}error:.*' "$o/away-build.log" | sort -u | head -5 | cut -c1-240 > "$o/away.why"; [ -s "$o/away.why" ] && return 1
    no "its build broke off ($end)"; return 2
  fi
  rm -rf "${o:?}/away" "${o:?}/away.new"; mkdir -p "$o/away"
  for v in 1 2; do rm -rf "${o:?}/away.new"; perl -e 'alarm shift; exec @ARGV' 900 gh run download "$run" -R "$AWAY" -n program -D "$o/away.new" 2>> "$o/away.log" && break; done
  [ -f "$o/away.new/program.tgz" ] && tar -xzf "$o/away.new/program.tgz" -C "$o/away" || { no "the program could not be fetched"; return 2; }
  rm -rf "${o:?}/away.new"
  [ "$(cat "$o/away/built-from")" = "$(cat "$o/away.commit")" ] && [ -x "$o/away/CoworkerCode" ] && [ -d "$o/away/Sparkle.framework" ] || { no "what came back is not this source"; return 2; }
  echo "compiled on GitHub after $(((SECONDS - s) / 60)) min"
}
# checked TREE SOURCE OUT: the copy is public, for good. Nothing goes there with a key, an address of ours or this Mac's user name in it.
checked() {
  local x=$3/away.look; rm -rf "${x:?}"; mkdir -p "$x"; : > "$3/away.why"
  GIT_DIR=$W/away.git git archive "$1" | tar -x -C "$x" || { echo "what goes out could not be looked through" > "$3/away.why"; return 1; }
  command -v gitleaks >/dev/null || { echo "gitleaks is missing, and nothing goes out unseen: brew install gitleaks" > "$3/away.why"; return 1; }
  gitleaks dir "$x" -c "$2/tests/github/gitleaks.toml" --no-banner --redact --report-format csv --report-path "$3/away.leaks" >/dev/null 2>&1 \
    || { [ -s "$3/away.leaks" ] || { echo "the look for keys did not work: is tests/github in the source?" > "$3/away.why"; return 1; }
      echo "something in it looks like a key: $(tail -n +2 "$3/away.leaks" 2>/dev/null | cut -d, -f1,3,6 | sed "s|$x/||" | head -3 | tr '\n' ' ')" > "$3/away.why"; return 1; }
  (cd "$x" && LC_ALL=C /usr/bin/grep -rnIoE "[A-Za-z0-9._+-]+@(theunivation|univation|humanlike|founderlike|dikio|gmail|icloud)\.[a-z]+|$(id -un)" . | /usr/bin/grep -vE ':a@gmail\.com$|@api\.humanlike|:x@') | head -5 | cut -c1-160 > "$3/away.why"
  [ -s "$3/away.why" ] && return 1; rm -rf "${x:?}"
}
# quiet SOURCE: this Mac has room to test: under 40 % busy, nobody compiles or tests the app here, 2 GB are free, and its sound system answers
# (web pages in hidden windows hang without: 30 Dec 2026).
quiet() {
  [ -z "${NOTHERE:-}" ] || return 1; local idle; pgrep -f 'swift-frontend|swift-build' >/dev/null && return 1; [ -d "$UNSEEN" ] && return 1; [ "$(free)" -ge 2000 ] || return 1
  idle=$(top -l 2 -n 0 -s 3 2>/dev/null | awk '/^CPU usage/ {v = $7} END {print int(v)}'); [ "${idle:-0}" -ge 60 ] || return 1
  perl -e 'alarm 10; exec @ARGV' python3 -I "$1/tests/unseen/sound-answers.py" >/dev/null 2>&1
}
# groups: one line for each group of suites of run $run: its number, how it stands (did, works, waits, lost) and its jobs. A group can ask for two
# kinds of Mac at once (tests/github/mac.yml): the first one that comes does it, the other leaves again without running a suite.
groups() {
  gh api "repos/$AWAY/actions/runs/$run/jobs?per_page=50" --jq '.jobs[]|select((.name|startswith("Suites ")) and .conclusion!="skipped")|[(.name|split(" ")[1]), .id,
    (if .status=="in_progress" then "works" elif .status!="completed" then "waits" elif any(.steps[]?; .name=="Suites" and (.conclusion=="success" or .conclusion=="failure")) then "did" else "lost" end)]|@tsv' 2>/dev/null \
    | awk '{n["did"]=4; n["works"]=3; n["waits"]=2; n["lost"]=1; if (n[$3] > n[is[$1]]) is[$1]=$3; ids[$1]=ids[$1] " " $2} END {for (g in is) print g, is[g] ids[g]}' | sort
}
# fetched OUT SOURCE [SUITE...]: waits for the suites of run $run and puts what they said into OUT/results. A group that no Mac was free for in 15
# minutes is dropped by GitHub unbegun. After 10 minutes in line its suites run here if this Mac is quiet (30 Dec 2026: 24 such waits in nine
# releases); else it is asked for again, eight times at most. 3: nothing had begun, and a newer release goes on instead.
fetched() {
  local o=$1 src=$2 s=$SECONDS look=600 st= again=0 v lost here= n want=; shift 2; [ -n "$run" ] || return 1
  while [ $((SECONDS - s)) -lt 14400 ]; do
    sleep 10; v=$(groups); st=$(gh run view "$run" -R "$AWAY" --json status -q .status 2>/dev/null)
    # All of them are done: what is still in line there was only the second try for one.
    [ -z "$v" ] || grep -qv '^[^ ]* did ' <<<"$v" || break
    if [ "$st" != completed ]; then
      if [ -z "$here" ] && [ $((SECONDS - s)) -ge $look ]; then look=$((SECONDS - s + 60)); [ -n "$v" ] && ! grep -q '^[^ ]* works ' <<<"$v" && quiet "$src" && { here=1; gh run cancel "$run" -R "$AWAY" >/dev/null 2>&1; }; fi
      continue
    fi
    v=$(groups); lost=$(grep '^[^ ]* lost ' <<<"$v"); [ -n "$lost" ] || { here=; break; }
    # A newer release waits for its turn: that one goes on instead (turn).
    grep -q '^[^ ]* did ' <<<"$v" || ! newer || { run=; return 3; }
    [ -z "$here" ] && quiet "$src" && here=1; [ -n "$here" ] && break
    [ $again -lt 8 ] || break
    again=$((again + 1)); echo "GitHub had no free Mac for $(wc -l <<<"$lost" | tr -d ' ') of the groups: asked again"
    # Those that are done stay so: then one job is asked for, each time the other kind of Mac.
    if grep -q '^[^ ]* did ' <<<"$v"; then read -r -a n <<<"$(head -1 <<<"$lost" | cut -d' ' -f3-)"; gh run rerun -R "$AWAY" --job "${n[$((again % ${#n[@]}))]}" >/dev/null 2>&1; else gh run rerun "$run" -R "$AWAY" --failed >/dev/null 2>&1; fi; sleep 20
  done
  [ "$st" = completed ] || gh run cancel "$run" -R "$AWAY" >/dev/null 2>&1
  rm -rf "${o:?}/away.results"; gh run download "$run" -R "$AWAY" -p 'results-*' -D "$o/away.results" 2>> "$o/away.log"
  mkdir -p "$o/results"; for st in "$o"/away.results/*/*.txt; do [ -f "$st" ] && cp "$st" "$o/results/"; done; cat "$o"/away.results/*/suites.log > "$o/results/away.log" 2>/dev/null; run=
  [ -n "$here" ] || return 0
  for n in ${*:-$ALL}; do case " $NEAR " in *" $n "*) continue;; esac; [ -s "$o/results/$n.txt" ] || want="$want $n"; done
  [ -z "$want" ] || { echo "GitHub has no free Mac and this one is quiet, so here:$want"; (row "$([ -x "$o/bin/CoworkerCode" ] && echo "$o/bin" || echo "$o/away")/CoworkerCode" "$src" "$o/results" $want) > "$o/here.log" 2>&1; }
}
# rounds BIN SOURCE OUT SUITE...: those that aren't clean run again, all of them at once, twice at most (one after another took 24 minutes: 30 Dec 2026).
rounds() {
  local bin=$1 src=$2 o=$3 n t out; shift 3
  for t in 1 2; do out=$(bad "$o" "$@"); [ -n "$out" ] || return 0; echo "once more: $out"
    for n in $out; do mv "$o/$n.txt" "$o/$n.round$t.txt" 2>/dev/null; done; suites "$bin" "$src" "$o" $out; tail -n "$(wc -w <<<"$out" | tr -d ' ')" "$o/suites.log"; done
}
# row BIN SOURCE OUT SUITE...: on one Mac, three rows at once as in `suites`.
row() {
  local bin=$1 src=$2 o=$3 n out; shift 3; suites "$bin" "$src" "$o" "$@"; cat "$o/suites.log"; rounds "$bin" "$src" "$o" "$@"
  grep -h '^SLOW' "$o"/*.txt 2>/dev/null | sort -t' ' -k3 -nr | head -20
  out=$(bad "$o" "$@"); [ -z "$out" ] && exit 0; echo "not clean: $out"; for n in $out; do echo "--- $n"; grep -hE '^FAIL|^Ended|Fatal' "$o/$n.txt" | cut -c1-400 | head -20; tail -5 "$o/$n.txt" | cut -c1-400; done; exit 1
}
# Few Macs work for us at a time (28 Dec 2026): while a release is in line there, a private copy's run waits here.
releaseFirst() {
  local n s=$SECONDS said=
  while [ $((SECONDS - s)) -lt 7200 ]; do
    n=$(gh api "repos/$AWAY/actions/runs?branch=main&status=queued" --jq .total_count 2>/dev/null); [ "${n:-0}" -gt 0 ] || return 0
    [ -n "$said" ] || { echo "a release is in line at GitHub: this one waits for it"; said=1; }; sleep 30
  done
}
# farBuild NAME: compiled on GitHub. farTest NAME [SUITE...]: the suites on that program there, those of NEAR here.
same() { [ -s "$D/github/run" ] && diff -rq -x .build -x .github -x .DS_Store "$D/src" "$D/github/src" >/dev/null 2>&1; }
farBuild() {
  named "$1"; [ -d "$D/src" ] || die "there is no copy $1"; local o=$D/github
  rm -rf "${o:?}"; mkdir -p "$o" "$D/bin"; cp -cR "$D/src" "$o/src"; releaseFirst; away "$o/src" "$o" "$1"; case $? in 0) ;; 1) echo "it can't be built like this:"; cat "$o/away.why"; exit 1;; *) exit 1;; esac
  rm -rf "${D:?}/bin/CoworkerCode" "${D:?}/bin/Sparkle.framework"; cp -cR "$o/away/CoworkerCode" "$o/away/Sparkle.framework" "$D/bin/"; echo "$run" > "$o/run"
}
farTest() {
  named "$1"; local name=$1 o=$D/github b n far= near= miss= need why; shift
  if [ "${1:-}" = all ]; then set --; FULL=1; fi
  [ $# -gt 0 ] || { wanted "$D/src" < <(cd "$D" && git diff --no-index --name-only base src | sed 's|^[^/]*/||' | grep -vE '^\.(build|github)/|\.DS_Store$'); echo "$why"; }
  for n in "$@"; do case " $ALL " in *" $n "*) ;; *) code=2; die "there is no suite $n";; esac; done
  same || farBuild "$name"; mkdir -p "$o/results"
  for n in ${@:-$need}; do case " $NEAR " in *" $n "*) [ $# -gt 0 ] && near="$near $n";; *) far="$far $n"; [ -s "$o/results/$n.txt" ] || miss="$miss,$n";; esac; done
  if [ -n "$miss" ]; then
    releaseFirst; sent "$o/src" "$o" "$name" "+suites program-from:$(cat "$o/run") only:${miss#,}" || { cat "$o/away.why"; exit 1; }
    echo "GitHub tests it: https://github.com/$AWAY/actions/runs/$run"; fetched "$o" "$o/src" ${miss//,/ }
  fi
  [ -n "$near" ] && suites "$D/bin/CoworkerCode" "$D/src" "$o/results" $near
  b=$(bad "$o/results" $far $near); echo "$(passed "$o/results") checks passed, logs in $o/results"; [ -z "$b" ] && exit 0
  echo "not clean: $b"; for n in $b; do grep -hE '^FAIL|^Ended|Fatal' "$o/results/$n.txt" 2>/dev/null | cut -c1-400 | head -8; done; exit 1
}

# covers NAME: which suite runs through which file. GitHub compiles a program that counts and runs the suites on it; tests/covers.txt of the copy is new then.
covers() {
  named "$1"; [ -d "$D/src" ] || die "there is no copy $1"; local o=$D/covers; rm -rf "${o:?}"; mkdir -p "$o"; cp -cR "$D/src" "$o/src"
  releaseFirst; away "$o/src" "$o" "$1-covers" "+suites +covers" || { cat "$o/away.why"; exit 1; }
  NOTHERE=1; fetched "$o" "$o/src"; COVERS_KEEP=$o/functions.json python3 -I "$D/src/tests/github/covers.py" "$o/away/CoworkerCode" "$o"/away.results/*/prof > "$o/covers.txt" || exit 1
  cp "$o/covers.txt" "$D/src/tests/covers.txt"; echo "$(grep -vc '^#' "$o/covers.txt") files in tests/covers.txt of $1"; exit 0
}

# --- the release ----------------------------------------------------------------------------------------------------------------------
handIn() {
  local n=$1 title=$2 e=$Q/$1; [ -d "$D/src" ] || die "there is no copy $n"; [ -n "$title" ] || { code=2; die 'give it a title: ./publish.sh go NAME "Title" < notes.txt'; }
  [ -t 0 ] && { code=2; die "the changes come on stdin, one a line"; }
  rm -rf "${e:?}.new" "${e:?}"; mkdir -p "$e.new"; grep -v '^[[:space:]]*$' > "$e.new/notes.txt" || die "no changes were given"
  grep -q $'\xe2\x80\x94\|\xe2\x80\x93' "$e.new/notes.txt" && die "no long dashes in the changes, please"
  rm -rf "${D:?}/src/.build" "${D:?}/base/.build"; find "$D/src" -name .DS_Store -delete
  (cd "$D" && git diff --no-index --binary --full-index --no-color base src) > "$e.new/change.patch"; [ -s "$e.new/change.patch" ] || die "$n changes nothing"
  echo "$title" > "$e.new/title"; mv "$e.new" "$e"
}
lock() {
  local p said=
  # LOCK_FROM=<pid>: whoever holds it hands it over, and nobody comes in between.
  [ -n "${LOCK_FROM:-}" ] && [ "$(cat "$L/pid" 2>/dev/null)" = "$LOCK_FROM" ] && { echo $$ > "$L/pid"; return; }
  until mkdir "$L" 2>/dev/null; do
    p=$(cat "$L/pid" 2>/dev/null); if [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; then rm -rf "${L:?}"; continue; fi
    [ -n "$said" ] || { echo "another release runs: this one waits, or goes along with it"; said=1; }; sleep 5
    [ -d "$Q/$1" ] || [ -f "$W/failed/$1/why" ] || { p=$(cat "$W/$1/published" 2>/dev/null); [ -n "$p" ] && { echo "$p"; exit 0; }; }
    [ -f "$W/failed/$1/why" ] && { echo "NOT published: $(cat "$W/failed/$1/why")"; exit 1; }
  done; echo $$ > "$L/pid"
}
go() {
  named "$1"; [ -d "$Q/$1" ] && die "$1 is handed in already: ./publish.sh wait $1"
  rm -rf "${W:?}/failed/$1"; rm -f "$D/published"; handIn "$1" "${2:-}"; : > "$D/go.log"
  # In a session of its own: a chat that is closed, stopped or moved to another account used to take the release with it.
  apart "$D/go.log" _release "$1"
  follow "$1"
}
apart() { perl -MPOSIX -e 'exit 0 if fork; POSIX::setsid(); my $l=shift; open STDIN,"</dev/null"; open STDOUT,">>",$l; open STDERR,">&STDOUT"; exec @ARGV' "$1" "$SELF/publish.sh" "${@:2}"; }
# Only an already published successor can interrupt release tests. The release,
# private builds and the processes following "after" have their own sessions.
testing() { ps -ww -o command= -p "${1:-0}" 2>/dev/null | grep -q 'publish.sh _tests'; }
toTest() { [ -f "$1/out" ] && [ ! -f "$1/tests.done" ] && [ ! -f "$1/tested" ]; }
newer() { local m; [ -n "${N:-}" ] || return 1; for m in "$W"/auto*/turn; do m=${m%/turn}; [ "${m##*auto}" -gt "$N" ] 2>/dev/null && toTest "$m" && testing "$(cat "$m/tests.pid" 2>/dev/null)" && return 0; done; return 1; }

# apart starts each worker in a session of its own. Verify the process group,
# path, build number and pid file before signalling any part of that session.
stopTests() {
  local p=$1 group commandLine n m
  [[ "$p" =~ ^[1-9][0-9]+$ ]] && [ "$p" -gt 1 ] || return 1
  read -r group commandLine < <(ps -ww -p "$p" -o pgid=,command= 2>/dev/null) || return 1
  n=${commandLine##* }
  [ "$group" = "$p" ] && [ "$commandLine" = "/bin/bash $SELF/publish.sh _tests $n" ] &&
    [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -lt "$N" ] || return 1
  m=$W/auto$n
  toTest "$m" && [ "$(cat "$m/tests.pid" 2>/dev/null)" = "$p" ] || return 1
  echo "Stopping tests of $n for published build $N"
  kill -TERM -- "-$p"
}

turn() {
  local m n p l=$W/tests.lock said= stopped= inherited= oldNeed oldFull
  touch "$R/turn" || die "cannot register tests for $N"
  while :; do
    if ! newer; then
      p=$(readlink "$l")
      if [ -z "$p" ]; then
        ln -sn $$ "$l" 2>/dev/null && break
      elif ! testing "$p"; then
        [ "$(readlink "$l")" = "$p" ] && rm -f "$l"
        continue
      elif [ "$p" != "$stopped" ] && stopTests "$p"; then
        stopped=$p
      fi
    fi
    [ -n "$said" ] || { echo "waiting for the release test lock"; said=1; }; sleep 1
  done

  # Persist the union before redirecting even one waiter. If C replaces B while
  # B is running A's checks, C must inherit A's suites and daily check too.
  for m in "$W"/auto*/tests.env; do
    m=${m%/tests.env}; n=${m##*auto}; [ "$n" -lt "$N" ] 2>/dev/null && toTest "$m" || continue
    oldNeed=$(source "$m/tests.env" && echo "$need") || die "cannot read suites of $n"
    oldFull=$(source "$m/tests.env" && echo "$full") || die "cannot read daily check of $n"
    need="$need $oldNeed"; [ -z "$oldFull" ] || full=1
    inherited="$inherited $n"
  done
  need=$(for n in $ALL; do case " $need " in (*" $n "*) echo "$n";; esac; done | xargs)
  if [ -n "$inherited" ]; then
    printf 'need=%q why=%q full=%q dmg=%q\n' "$need" "$why" "$full" "$dmg" > "$R/tests.env.new" &&
      mv "$R/tests.env.new" "$R/tests.env" || die "cannot save inherited suites for $N"
  fi
  for n in $inherited; do
    m=$W/auto$n
    stopTests "$(cat "$m/tests.pid" 2>/dev/null)" || :
    echo "TESTS of $n go on in $N" > "$m/tests.redirect" &&
      mv "$m/tests.redirect" "$m/tests.done" || die "cannot redirect tests of $n"
    rm -rf "$m/tests.pid" "$m/bin"; echo "the tests of $n go on here"
  done
}
# tests N: the suites of release N. They begin when its program is there and go on after it is out (30 Dec 2026: people get a build sooner than its
# tests end): three on this Mac, the others at GitHub, on the very app people download, so that nothing waits for a compile. Once a day
# GitHub also compiles it from nothing, beside that. OUT/tests.done says how they ended; what isn't clean is run in every release until it is.
tests() {
  local N=$1 R=$W/auto$1 need= why= full= dmg= t n out open rest far=0 w= whole=0 near; cd "$R" || exit 1; echo $$ > tests.pid; rm -f tests.done turn tested; source ./tests.env; run=
  trap 'trap "" TERM INT; [ -n "$run" ] && gh run cancel "$run" -R "$AWAY" >/dev/null 2>&1; [ "$(readlink "$W/tests.lock")" = $$ ] && rm -f "$W/tests.lock"; kill $(jobs -p) 2>/dev/null; exit 143' TERM INT
  until [ -f "$R/out" ]; do kill -0 "$(cat "$R/release.pid")" 2>/dev/null || { sleep 1; [ -f "$R/out" ] || { echo "it was not published, so nothing is tested"; exit 1; }; }; sleep 1; done
  turn
  sent "$R/$IN" "$R" main "+suites only:${need// /,} program-dmg:$dmg"; far=$?
  (suites "$R/bin/CoworkerCode" "$R/$IN" "$R/results" $NEAR; rounds "$R/bin/CoworkerCode" "$R/$IN" "$R/results" $NEAR) > "$R/near.log" 2>&1 & near=$!
  if [ $far = 0 ]; then echo "GitHub tests it: https://github.com/$AWAY/actions/runs/$run"
    [ -z "$full" ] || { mkdir -p "$R/whole"; (away "$R/$IN" "$R/whole" whole) > "$R/whole.log" 2>&1 & w=$!; }
    # GitHub had no Mac for it, and a newer one waits: that one takes this one's suites along and ends it. Should it be gone, this one asks again.
    while :; do fetched "$R" "$R/$IN" $need; [ $? = 3 ] || break; echo "no Mac was free, and a newer release waits"; rm -f "$W/tests.lock"; turn
      sent "$R/$IN" "$R" main "+suites only:${need// /,} program-dmg:$dmg" || break; done
  elif [ $far = 2 ]; then echo "GitHub can't: $(head -2 "$R/away.why"). Here, when this Mac is quiet"; t=$SECONDS; until quiet "$R/$IN"; do [ $((SECONDS - t)) -gt 7200 ] && break; sleep 60; done
    rest=; for n in $need; do case " $NEAR " in *" $n "*) ;; *) rest="$rest $n";; esac; done
    [ $((SECONDS - t)) -gt 7200 ] || (row "$R/bin/CoworkerCode" "$R/$IN" "$R/results" $rest) > "$R/here.log" 2>&1; fi
  wait $near; out=$(bad "$R/results" $need)
  open=" $(cat "$W/not-clean" 2>/dev/null) "; for n in $need; do open=${open/ $n / }; done; echo $open $out > "$W/not-clean"
  touch "$R/tested"; rm -f "$W/tests.lock"
  # What it couldn't compile today for another reason than the code, the next release asks for again.
  [ -z "$w" ] || { wait $w; whole=$?; rm -rf "$R/whole/away"; }; [ -z "$full" ] || [ $far = 0 ] && [ $whole != 2 ] || rm -f "$W/every-suite"
  if [ -z "$out" ] && [ $far != 1 ] && [ $whole != 1 ]; then
    echo "TESTS of $N CLEAN: $(passed "$R/results") checks ($why)" > tests.new; note "The tests of $N are clean" "$(passed "$R/results") checks ($why)."
  else
    { echo "TESTS of $N NOT CLEAN${out:+ after three rounds}: ${out:-GitHub}"; [ $far = 1 ] && echo "it can't go to GitHub: $(head -3 "$R/away.why")"; [ $whole = 1 ] && echo "GitHub can't compile it from nothing: $(head -3 "$R/whole/away.why")"
      for n in $out; do echo "--- $n: $R/results/$n.txt"; grep -hE '^FAIL|^Ended|Fatal' "$R/results/$n.txt" 2>/dev/null | cut -c1-400 | head -8 | grep . || echo "it did not run, or not to its end"; done; } > tests.new
    note "The tests of $N are NOT CLEAN: ${out:-GitHub}" "$(sed -n '2,6p' tests.new | cut -c1-300 | tr '\n' ' ')" "Whose change it is mends it now and hands it in with go. These suites run in every release until they are clean."
  fi
  mv tests.new tests.done; cat tests.done; rm -rf "$R/bin" tests.pid
}
# after N|NAME: waits for the tests of a release that is out. 0: clean, 1: not. Cut off (the Mac restarted), they begin again.
after() {
  local n=${1:-} i=0 r v; [[ $n =~ ^[0-9]+$ ]] || { named "$n"; n=$(sed -n 's/^PUBLISHED [^(]*(\([0-9]*\)).*/\1/p' "$D/published" 2>/dev/null); }
  r=$W/auto$n; [ -n "$n" ] && [ -f "$r/tests.env" ] || die "there are no tests of ${1:-} to wait for"
  until [ -f "$r/tests.done" ]; do
    if kill -0 "$(cat "$r/tests.pid" 2>/dev/null)" 2>/dev/null; then i=0; else i=$((i + 1)); fi
    if [ $i -ge 4 ]; then [ -x "$r/bin/CoworkerCode" ] || die "the tests of $n were cut off and its program is gone"; i=0
      # Several chats wait for the same tests: one of them begins them again.
      if mkdir "$r/again" 2>/dev/null; then echo "they were cut off: once more"; apart "$r/tests.log" _tests "$n"; sleep 10; rmdir "$r/again"; fi; fi
    sleep 5
  done
  cat "$r/tests.done"; v=$(sed -n 's/^TESTS of [0-9]* go on in \([0-9]*\)$/\1/p' "$r/tests.done"); [ -z "$v" ] || { after "$v"; return; }
  grep -q '^TESTS of [0-9]* CLEAN' "$r/tests.done"
}
follow() {
  named "$1"; local seen=0 n i=0 last; [ -f "$D/go.log" ] || die "$1 was never handed in"
  while :; do
    n=$(wc -l < "$D/go.log"); [ "$n" -gt "$seen" ] && { sed -n "$((seen + 1)),${n}p" "$D/go.log"; seen=$((n)); }
    last=$(grep -E '^(PUBLISHED|NOT published|DRY:|STOP:)' "$D/go.log" | tail -1)
    case "$last" in PUBLISHED*|DRY:*) exit 0;; ?*) exit 1;; esac
    # Gone without a last word (the Mac restarted, or somebody ended it): two looks, for it may only just have begun.
    if pgrep -f "publish.sh _release $1\$" >/dev/null; then i=0; else i=$((i + 1)); [ $i -ge 5 ] && { echo "NOT published: the release was cut off. See ./publish.sh status, then go again"; exit 1; }; fi
    sleep 2
  done
}
release() {
  named "$1"; local me=$1 dry=${DRY:-} e n b t N R s=$SECONDS tag took=() out; lock "$me"; trap 'rm -rf "${L:?}"' EXIT; trap 'exit 143' TERM INT
  # Before anything is changed: the change leaves the queue, or another release would take it along later.
  early() { rm -rf "${W:?}/failed/$me"; mv "$Q/$me" "$W/failed/$me"; echo "$1" > "$W/failed/$me/why"; echo "NOT published: $1"; exit 1; }
  cd "$T" || exit 1; source version.env; N=$((BUILD + 1)); R=$W/auto$N; tag="$VERSION-$N"
  # One of this script's that was cut off (the Mac restarted) left its changes here; they are still handed in or in its folder.
  if [ -f "$W/release.mark" ]; then n=$(cat "$W/release.mark"); echo "cleaning up after $n, which was cut off"; git restore -q --source=HEAD --staged --worktree . && git clean -fdq . ; source version.env; N=$((BUILD + 1)); R=$W/auto$N; tag="$VERSION-$N"; rm -f "$W/release.mark"; fi
  # One that is made by hand says so in the notes.
  t=$(grep -E "^## .*: $N (is TAKEN|is OUT|was a DRY|NOT published)" "$NOTES" | tail -1); [[ $t == *"is TAKEN"* && $t != *"by publish.sh"* ]] && early "$N is being released by hand (STATE.md)"
  [ -z "$(git status --porcelain .)" ] || early "the source here has changes nobody handed in: git status"
  git fetch -q origin "$(git branch --show-current)" || early "GitHub can't be reached"; [ "$(git rev-parse HEAD)" = "$(git rev-parse '@{u}')" ] || early "the branch and GitHub differ"
  [ "$(curl -fsSL "$LIVE/latest.json?v=$(date +%s)" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["build"])')" = "$BUILD" ] || early "the public build is not $BUILD"
  # What a compile takes, the program, the app, the DMG and what the suites write.
  room 2000 || early "too little disk is free: $(free) MB"
  rm -rf "${R:?}"; mkdir -p "$R/results" "$R/$IN/.build"; : > "$R/notes.txt"
  # Cut off: everything it started ends first, or the build goes on and writes into the source that was just taken back.
  endAll() { trap '' TERM; if [ "$(ps -o pgid= -p $$ | tr -d ' ')" = $$ ]; then kill -TERM 0; else kill $(jobs -p); fi 2>/dev/null; sleep 1; }
  back() { cd "$T" && git restore -q --source=HEAD --staged --worktree . && git clean -fdq . ; }
  fail() { local x; set -- "$(tr '\n' ' ' <<<"$1")"; back; for x in "${took[@]}"; do rm -rf "${W:?}/failed/$x"; mv "$Q/$x" "$W/failed/$x"; echo "$1" > "$W/failed/$x/why"; done
    note "$N NOT published ($1): ${took[*]}" "The source is as it was; the changes are in .build/work/failed, logs in .build/work/auto$N. The number is free."; echo "NOT published: $1"; echo "logs: $R"; exit 1; }
  echo "$N" > "$W/release.mark"
  trap 'back; rm -f "$W/release.mark"; rm -rf "${L:?}"; for n in $(pgrep -f "$SELF/publish.sh _tests $N\$"); do kill -TERM -- "-$n" 2>/dev/null; done; [ -n "$run" ] && gh run cancel "$run" -R "$AWAY" >/dev/null 2>&1' EXIT; trap 'endAll; exit 143' TERM INT
  # In the order they were handed in: one that was made on top of another comes after it.
  for e in $(ls -dtr "$Q"/*/ 2>/dev/null); do e=${e%/}; n=$(basename "$e"); [[ " ${took[*]:-} " == *" $n "* || $n == *.new ]] && continue; [ -n "$dry" ] && [ "$n" != "$me" ] && continue
    if (cd "$T/../.." && git apply -p2 --3way --directory=$IN "$e/change.patch") > "$R/apply-$n.log" 2>&1; then took+=("$n"); cat "$e/notes.txt" >> "$R/notes.txt"
    else back; rm -rf "${W:?}/failed/$n"; mv "$e" "$W/failed/$n"; echo "it doesn't fit on $BUILD any more: make a new copy and bring the change over" > "$W/failed/$n/why"
      [ "$n" = "$me" ] && { echo "NOT published: $(cat "$W/failed/$n/why")"; exit 1; }
      # What had gone on before is put on again.
      for b in ${took[@]+"${took[@]}"}; do (cd "$T/../.." && git apply -p2 --3way --directory=$IN "$Q/$b/change.patch") >> "$R/apply-$n.log" 2>&1; done; fi; done
  note "$N is TAKEN: ${took[*]}, by publish.sh" "Built in the worktree; no changes there until a line says $N is OUT. Logs in .build/work/auto$N."
  echo "$N: ${took[*]}"
  for n in $PARTS; do [ -e "$n" ] && cp -cR "$n" "$R/$IN/"; done
  server "$R"
  local pre= made need why full dmg; wanted "$T" release < <(git diff --name-only --relative HEAD -- .); echo "$why"
  # Compiled on this Mac, only what changed (build.sh, quick): one to two minutes, and no waiting for a Mac at GitHub (30 Dec 2026). ON=github: there.
  if [ "${ON:-}" = github ]; then
    for t in 1 2 3; do away "$R/$IN" "$R" main; case $? in 0) pre=$R/away; break;; 1) fail "it can't be built like this: $(head -2 "$R/away.why")";; esac; [ $t = 3 ] || sleep 60; done
    [ -n "$pre" ] || fail "$(cat "$R/away.why"). Nothing was compiled on this Mac"
  fi
  local lines=(); while IFS= read -r b; do lines+=("$b"); done < "$R/notes.txt"
  (QUICK=1 PREBUILT=$pre HEAVY_SLOTS=9 "$HEAVY" ./release.sh --no-upload "${lines[@]}" > "$R/release.log" 2>&1; echo "exit $?" >> "$R/release.log") & b=$!
  until grep -q "^Shipped Coworker Code $VERSION ($N)" "$R/release.log" 2>/dev/null; do kill -0 $b 2>/dev/null || fail "it doesn't build: $(grep -m3 'error:' "$R/release.log" | cut -c1-240)"; sleep 0.5; done
  echo "built and signed after $((SECONDS - s)) s: $(grep -m1 '^compiled ' "$R/release.log")"
  made=$(cat .build/made); dmg=Coworker-Code-$tag.dmg
  mkdir -p "$R/bin"; cp -c "$made/CoworkerCode" "$R/bin/"; cp -cR "$made/Sparkle.framework" "$R/bin/"
  # Its tests go on by themselves, and nothing waits for them (30 Dec 2026).
  echo $$ > "$R/release.pid"; printf 'need=%q why=%q full=%q dmg=%q\n' "$need" "$why" "$full" "$dmg" > "$R/tests.env"; apart "$R/tests.log" _tests "$N"
  # It has to open its window, though: one that doesn't can't update itself either, and nobody would ever get the next build. Apple takes longer.
  for t in 1 2 3; do suites "$R/bin/CoworkerCode" "$R/$IN" "$R/start" drag; clean "$R/start" drag && break; done
  clean "$R/start" drag || fail "it doesn't open as it should: $(grep -hE '^FAIL|^Ended' "$R/start/drag.txt" | cut -c1-200 | head -3)"
  wait $b; tail -1 "$R/release.log" | grep -q '^exit 0$' || fail "Apple's check or the packing failed (release.log)"
  echo "it opens, and Apple's check is done after $((SECONDS - s)) s"
  if [ -n "$dry" ]; then back; mv "$Q/$me" "$D/handed-in-dry" 2>/dev/null; rm -rf "release/$tag"; note "$N was a DRY run and is free again" "Nothing was published, committed or tested: ./publish.sh test $me does that."; echo "DRY: not published, the source is as it was ($((SECONDS - s)) s)"; exit 0; fi
  ./release.sh --upload-only "release/$tag" > "$R/upload.log" 2>&1 || { rm -f "$W/release.mark"; trap 'rm -rf "${L:?}"' EXIT; note "$N: the UPLOAD broke off" "Look at .build/work/auto$N/upload.log, then ./release.sh --upload-only release/$tag. The worktree holds the build, not committed."; die "the upload broke off: $R/upload.log. Again: ./release.sh --upload-only release/$tag"; }
  # It is public from here on: the source is never taken back.
  rm -f "$W/release.mark"; touch "$R/out"; [ -z "$full" ] || date +%s > "$W/every-suite"
  trap 'rm -rf "${L:?}"' EXIT
  { echo "Coworker Code $N: $(for n in "${took[@]}"; do cat "$Q/$n/title"; done | paste -sd';' - | sed 's/;/; /g')"; echo; sed 's/^/- /' "$R/notes.txt"; echo; echo "${COAUTHOR:-Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>}"; } > "$R/commit.txt"
  git add -A . && git commit -q -F "$R/commit.txt" && git push -q || echo "WARNING: it is public, but the commit or push failed: git status in $T" >&2
  t="PUBLISHED $VERSION ($N) in $(((SECONDS - s) / 60)) min $(((SECONDS - s) % 60)) s: ${took[*]}. Commit $(git rev-parse --short HEAD). $LIVE/Coworker-Code-$tag.dmg Its tests still run: ./publish.sh after $N"
  note "$N is OUT: ${took[*]}, by publish.sh" "Commit $(git rev-parse --short HEAD), pushed; the worktree equals the build and is free. The next number is $((N + 1)). Its tests still run ($why): ./publish.sh after $N"
  for n in "${took[@]}"; do mkdir -p "$W/$n"; echo "$t" > "$W/$n/published"; mv "$Q/$n" "$R/$n"; rm -rf "${W:?}/$n/obj" "${W:?}/$n/bin"; done
  echo "$t"
}
status() {
  source "$T/version.env"; echo "here: $VERSION ($BUILD), public: $(curl -fsSL "$LIVE/latest.json?v=$(date +%s)" | python3 -I -c 'import json,sys; j=json.load(sys.stdin); print(j["label"], j["published"])')"
  echo "handed in: $(ls "$Q" | tr '\n' ' ')"; [ -d "$L" ] && echo "a release runs (pid $(cat "$L/pid")): $(tail -1 "$(ls -td "$W"/auto*/results/suites.log 2>/dev/null | head -1)" 2>/dev/null)"
  local r; r=$(ls -td "$W"/auto*/tests.env 2>/dev/null | head -1); r=${r%/tests.env}; [ -n "$r" ] && { [ -f "$r/tests.done" ] && head -1 "$r/tests.done" || echo "the tests of ${r##*auto} still run"; }
  tail -4 "$NOTES" | cut -c1-240; echo "disk: $(free) MB free"
}
case "${1:-}" in new) shift; new "$@";; build) shift; if [ -n "${HERE:-}" ]; then build "$@"; else farBuild "$@"; fi;; test) shift; if [ -n "${HERE:-}" ]; then try "$@"; else farTest "$@"; fi;; go) shift; go "$@";; wait) shift; follow "$@";; covers) shift; covers "$@";; after) shift; after "$@";; _tests) shift; tests "$@";; _release) shift; release "$@";; status) status;; _suites) shift; suites "$@";; _row) shift; row "$@";; *) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 2;; esac
