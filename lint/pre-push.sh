#!/bin/sh
# Agent-sync pre-push secret gate (SYN PRD v0.3 5.6).
# Scans ADDED lines of outgoing commits against lint/secret-patterns.txt.
# Count-only output - secret values are never echoed.
# Bypass only by deleting this hook (PRD: no -NoLint escape; emergency = manual hook removal).
# 2026-10-09 fail-closed: grep rc>=2 (pattern failed to compile / engine error) aborts the
# push instead of counting as 0 hits. Before this fix, 2/13 rules hit "Invalid range end"
# and a planted Bearer token passed the gate silently (exit 0).

base=$(git rev-parse --verify -q "@{upstream}" 2>/dev/null)
if [ -z "$base" ]; then
  # First push (no upstream yet): the commit-time gate in sync.ps1 push already scanned staged content.
  exit 0
fi

patfile="lint/secret-patterns.txt"
if [ ! -f "$patfile" ]; then
  echo "[pre-push] blocked: secret rules missing"
  exit 6
fi

added=$(git diff "$base"..HEAD -U0 -- . ':(exclude)*.enc' ':(exclude)*.sha256' ':(exclude)*.lock' \
  | grep -E '^[+]')

rc=0
while IFS="	" read -r id flag rx; do
  case "$id" in '' | '#'*) continue ;; esac
  gi=""
  if [ "$flag" = "i" ]; then gi="-i"; fi
  n=$(printf '%s\n' "$added" | grep -E $gi -c -- "$rx")
  grc=$?
  if [ "$grc" -ge 2 ]; then
    echo "[pre-push blocked] SYN-E-LINT-002 pattern $id engine error (grep rc=$grc) - push aborted, fix lint/secret-patterns.txt"
    exit 6
  fi
  if [ "${n:-0}" -gt 0 ]; then
    echo "[pre-push blocked] SYN-E-LINT-001 $id: $n added line(s) (masked)"
    rc=5
  fi
done < "$patfile"

if [ "$rc" -ne 0 ]; then
  echo "[pre-push] push aborted - remove real values from source and commit again."
fi
exit $rc
