#!/bin/bash
# watch.sh OUT: what runs under the test every two seconds, and once where Codex stands when it takes long.
s=$SECONDS; while [ $((SECONDS - s)) -lt 560 ]; do echo "== $((SECONDS - s)) s"; ps -axo pid,ppid,etime,command | grep -E "codex|git |mcp|zsh|security|coworker" | grep -vE "grep|watch.sh|Runner" | cut -c1-170
  p=$(ps -axo pid,etime,command | awk '/bin\/codex(.real)? app-server/ && !/python|bash/ && $2 >= "00:08" {print $1; exit}'); [ -n "$p" ] && [ ! -f "$1/sample.txt" ] && { sample "$p" 1 -file "$1/sample.txt" >/dev/null 2>&1; a=$(pgrep -f 'CoworkerCode --agents codex' | tail -1); sample "$a" 1 -file "$1/sample-app.txt" >/dev/null 2>&1; }; sleep 2; done > "$1/watch.txt"
