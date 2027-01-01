#!/bin/bash
# The machines against a real SSH server on this Mac, as you, on a port of its own, with made-up GPUs (and a made-up Slurm): connect,
# look, watch, a connection that is cut, a key it doesn't take, another identity. Your ~/.ssh is neither read nor written.
#   APP=<bare build> tests/machines/run.sh            HIDDEN=<runner of unseen runs> also: a chat that connects one (tests/agents)
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); app=${APP:-$here/../../.build/debug/CoworkerCode}; W=$(mktemp -d "${TMPDIR:-/tmp}/coworker-machines.XXXXXX") || exit 1; W=$(cd "$W" && pwd -P) || exit 1
[ -n "$W" ] || exit 1          # the last lines below end what has this folder in its command line: with nothing in it, that would be everything
port=$((21000 + RANDOM % 9000)); servers=(); fails=0
trap 'kill ${servers[@]:-} 2>/dev/null; pkill -f "$W/" 2>/dev/null; rm -rf "$W"' EXIT
chmod 700 "$W"; mkdir -p "$W/box" "$W/slurm" "$W/data"
for k in host1 host2 mine other; do ssh-keygen -q -t ed25519 -N '' -f "$W/$k"; done; cp "$W/mine.pub" "$W/allowed"
cat > "$W/box/nvidia-smi" <<'X'
#!/bin/sh
echo "0, NVIDIA GeForce RTX 4090, $(( $(date +%s) % 40 + 60 )), 18200, 24564, 71, 402.31, 450.00"; echo "1, NVIDIA GeForce RTX 4090, 0, 3, 24564, 34, [N/A], 450.00"
X
cp "$W/box/nvidia-smi" "$W/slurm/"
cat > "$W/slurm/squeue" <<'X'
#!/bin/sh
# Everybody's jobs, as the script asks for them, and yours.
case "$*" in *tres-alloc*) echo "R|gpu|ga[001-002]|cpu=8,gres/gpu=2|2:00:00|"; echo "R|gpu|ga001|cpu=8|0:01:00|"; echo "PD|gpu||cpu=8,gres/gpu=1|1:00:00|"; echo "PD|gpu||cpu=8,gres/gpu=2|1:00:00|"; exit ;; esac
# The number of each, and the one it was handed in under: the first is a part of an array.
echo "811=810|RUNNING|3:12:05|1-00:00:00|1|gres/gpu:2|ga002|2026-12-25T18:00:00|train"; echo "812=812|PENDING|0:00|12:00:00|1|gres/gpu:1|(Priority)|2099-12-25T18:00:00|second | run"
X
cat > "$W/slurm/sinfo" <<'X'
#!/bin/sh
echo "ga001 gpu* gpu:rtx4090:4 gpu:rtx4090:3(IDX:0-2) mix 8/56/0/64 7-00:00:00 512000"; echo "ga002 gpu* gpu:rtx4090:4 gpu:rtx4090:4(IDX:0-3) alloc 64/0/0/64 7-00:00:00 512000"; echo "ga003 gpu* gpu:rtx4090:4 gpu:rtx4090:0 drain 0/0/64/64 7-00:00:00 512000"
X
cat > "$W/slurm/srun" <<'X'
#!/bin/sh
while case $1 in -*) true ;; *) false ;; esac; do shift; done; exec "$@"
X
chmod +x "$W"/box/* "$W"/slurm/*
serve() {  # serve PORT HOSTKEY BIN
  cat > "$W/sshd-$1" <<X
Port $1
ListenAddress 127.0.0.1
HostKey $W/$2
AuthorizedKeysFile $W/allowed
UsePAM no
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
PidFile none
SetEnv PATH=$W/$3:/usr/bin:/bin:/usr/sbin:/sbin
X
  /usr/sbin/sshd -D -e -f "$W/sshd-$1" 2>> "$W/sshd.log" & servers+=($!); last=$!
  for i in $(seq 1 50); do nc -z 127.0.0.1 "$1" 2>/dev/null && return; sleep 0.1; done
}
printf 'Host *\n  UserKnownHostsFile %s/known\n  GlobalKnownHostsFile /dev/null\n  IdentityAgent none\n' "$W" > "$W/config"
export COWORKER_SSH_CONFIG="$W/config" COWORKER_CODE_SUPPORT="$W/data"
ok() { if [[ "$2" == *"$3"* ]]; then echo "PASS  machines: $1"; else echo "FAIL  machines: $1: $(echo "$2" | tr '\n' ' ' | cut -c1-500)"; fails=$((fails + 1)); fi; }
go() { perl -e 'alarm shift; exec @ARGV or die' "$1" "$app" --machines "${@:2}" 2>&1; }
me=$(id -un); line="ssh -i $W/mine $me@127.0.0.1 -p $port"
serve $port host1 box; first=$last; serve $((port + 1)) host1 slurm
out=$(go 30 connect "ssh -i $W/other $me@127.0.0.1 -p $port" No); ok "a key it doesn't take is said so" "$out" "didn't take your key"
out=$(go 30 connect "ssh -i $W/mine $me@127.0.0.1 -p $((port + 7))" No); ok "a port where nothing listens is said so" "$out" "SSH isn't, on that port"
out=$(go 30 connect "$line" Box); ok "connects" "$out" "Connected."; ok "finds both cards" "$out" "2 × RTX 4090 · 1 free"; ok "a value one doesn't tell is left out" "$out" "GPU 1 (RTX 4090): 0% busy, memory 0 of 24 GB, 34 °C, free"
out=$(go 30 list); ok "keeps it, and only what connected" "$out" "- Box: ssh -p $port"; ok "with the line for the terminal" "$out" "$me@127.0.0.1"
out=$(go 30 connect "ssh -i $W/mine $me@127.0.0.1 -p $((port + 1))" Cluster); ok "a cluster: its free GPUs, broken ones apart" "$out" "1 of 12 GPUs free, 4 out of service"
ok "a cluster: the GPUs of a running job" "$out" "GPU 0 (RTX 4090)"; ok "a cluster: why a job waits" "$out" "“second | run”: pending, waits for its turn, starts about "
ok "a cluster: how many are busy and how many wait" "$out" "7 busy. 3 computers, each with 4 GPUs, 512 GB RAM and 64 cores. 2 jobs wait · jobs up to 7d"
go 40 watch Box 16 > "$W/watch.txt" & w=$!; sleep 6
# Only by its parent: with -f and a pattern before -P, macOS takes "-P" for a pattern too, and ended every agent with that in its command line (25 Dec 2026).
(exec -a "bystander -P $first sshd" sleep 60) & by=$!; servers+=($by); sleep 0.3
n=$(grep -c 'GPU 0' "$W/watch.txt"); pkill -P "$first"
sleep 0.3; kill -0 $by 2>/dev/null && ok "cutting it ends nothing else on this Mac" yes yes || ok "cutting it ends nothing else on this Mac" "a program beside it was ended" never
wait $w; m=$(grep -c 'GPU 0' "$W/watch.txt"); [ "$n" -ge 2 ] && [ "$m" -ge $((n + 2)) ] && ok "goes on by itself after a cut connection" yes yes || ok "goes on by itself after a cut connection ($n, then $m)" "$(cat "$W/watch.txt")" never
sleep 5; left=$(pgrep -fl 'look look' | grep -v pgrep | grep -c . ); [ "$left" = 0 ] && ok "nothing of it stays on the machine" yes yes || ok "nothing of it stays on the machine" "$(pgrep -fl 'look look' | cut -c1-200)" never
kill "$first"; sleep 0.5; serve $port host2 box
out=$(go 30 status box); ok "another identity at the same address is refused" "$out" "another identity"
if [ -n "${HIDDEN:-}" ]; then
  rm -f "$W/known" "$W/data/machines.json"
  AGENTS_ONLY=machines AGENTS_SSH="$line" APP=$HIDDEN "$here/../agents/run.sh" scripted > "$W/chat.txt" 2>&1; grep -E '^(PASS|FAIL)' "$W/chat.txt" || { echo "FAIL  machines: the chat's run: $(tail -3 "$W/chat.txt" | tr '\n' ' ')"; fails=$((fails + 1)); }
  grep -q '^FAIL' "$W/chat.txt" && fails=$((fails + 1))
fi
[ $fails = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
