#!/usr/bin/env bash
# Claim (lease) on the integration environment. There is one environment per machine, so sessions and people
# that use it at the same time overwrite each other's containers, databases, and images. Only one task at a time.
#
# The claim directory is filled in a temporary directory first and then renamed into place with rename(2).
# rename onto an existing non-empty directory fails, so exactly one claimant wins, and an interrupted claim
# never leaves a directory without a key.
#
# Usage: IT_KEY=<key> scripts/claim.sh claim     claim    (make claim K=<key> [N="note"] [WAIT=1] [ADOPT=1])
#        IT_KEY=<key> scripts/claim.sh release   release  (make release K=<key> [KEEP=1] [FORCE=1])
#        scripts/claim.sh who                    who holds it, and for how long it has been idle (make who)
#        IT_KEY=<key> scripts/claim.sh check     only check that the claim is mine (used by scripts and the Makefile)
#   key      ticket key or task name (letters, digits, ._-)
#   WAIT=1   if someone else holds it, wait until it is released (checks every 15 s, gives up after WAIT_MAX s, default 3600)
#   ADOPT=1  take over containers that are running with no claim on record (only when you are sure you started them)
#   KEEP=1   leave the containers running on release (default: stop them, so the next task does not find orphans)
#   FORCE=1  release someone else's claim. Confirm that task is finished or dead; an agent needs the user's approval
# Exit codes: 0 done, 2 usage error, 3 another task holds the environment
set -euo pipefail
. "$(dirname "$0")/lib.sh"
cmd="${1:-who}"; key="${IT_KEY:-}"
need_key() {
  [ -n "$key" ] || { echo "K=<key> is required (for example: make $cmd K=ticket-123)" >&2; exit 2; }
  case "$key" in *[!A-Za-z0-9._-]*) echo "A key uses only letters, digits, and ._-: $key" >&2; exit 2 ;; esac
}
warn_env_local() {
  if [ -f "$ROOT/.env.local" ] && grep -qE '^[A-Z0-9_]+_DIR=' "$ROOT/.env.local"; then
    echo "$1"; grep -E '^[A-Z0-9_]+_DIR=' "$ROOT/.env.local" | sed 's/^/  /'
  fi
}
try_claim() { # 0 = claimed, 1 = held by someone else
  local tmp="$CLAIM_DIR.tmp.$$"
  rm -rf "$tmp"; mkdir -p "$tmp"
  date +%s > "$tmp/since"; printf '%s\n' "${NOTE:-}" > "$tmp/note"; printf '%s\n' "$key" > "$tmp/key"; touch "$tmp/last"
  if python3 -c 'import os,sys; os.rename(sys.argv[1], sys.argv[2])' "$tmp" "$CLAIM_DIR" 2>/dev/null; then return 0; fi
  rm -rf "$tmp"; return 1
}
case "$cmd" in
  who)
    if [ -d "$CLAIM_DIR" ]; then echo "claimed: $(claim_desc)"; else echo "free"; fi
    n=$(it_running_count)
    [ "$n" = 0 ] || echo "$n containers running$([ -d "$CLAIM_DIR" ] || echo ' with no claim on record (find the owner; if they are yours: make claim K=<key> ADOPT=1)')"
    ;;
  check) require_claim ;;
  claim)
    need_key
    if [ "$(claim_key)" = "$key" ]; then echo "already claimed: $(claim_desc)"; exit 0; fi
    mkdir -p "$IT_STATE_DIR"
    if [ ! -d "$CLAIM_DIR" ]; then
      n=$(it_running_count)
      if [ "$n" != 0 ] && [ "${ADOPT:-0}" != 1 ]; then
        echo "$n containers are running with no claim on record. Another task may be using them, so the claim was not taken." >&2
        echo "Find the owner (an agent asks the user). If they are yours: make claim K=$key ADOPT=1" >&2; exit 3
      fi
    fi
    waited=0
    until try_claim; do
      if [ "${WAIT:-0}" != 1 ]; then
        echo "Another task holds the environment: $(claim_desc)" >&2
        echo "To wait: make claim K=$key WAIT=1. Never release someone else's claim or stop their containers." >&2; exit 3
      fi
      [ "$waited" -lt "${WAIT_MAX:-3600}" ] || { echo "Waited ${WAIT_MAX:-3600} s and it was not released: $(claim_desc)" >&2; exit 3; }
      [ $((waited % 300)) = 0 ] && echo "[claim] waiting: $(claim_desc)"
      sleep 15; waited=$((waited + 15))
    done
    echo "claimed: $(claim_desc)"
    n=$(it_running_count)
    [ "$n" = 0 ] || echo "took over $n running containers (ADOPT=1). To see which code they run: make code-check K=$key"
    warn_env_local "Note: .env.local already has *_DIR lines. Remove or fix any that are not for this task:"
    ;;
  release)
    need_key
    [ -d "$CLAIM_DIR" ] || { echo "nothing is claimed"; exit 0; }
    owner=$(claim_key)
    if [ "$owner" != "$key" ]; then
      [ "${FORCE:-0}" = 1 ] || { echo "Not your claim: $(claim_desc). Not released (if that task is finished or dead, confirm and use FORCE=1)." >&2; exit 3; }
      echo "force-releasing someone else's claim: $(claim_desc)"
    fi
    if [ "${KEEP:-0}" = 1 ]; then
      [ "$(it_running_count)" = 0 ] || echo "KEEP=1: containers left running. The next claim needs ADOPT=1."
    elif [ "$(it_running_count)" != 0 ]; then
      dcall down --remove-orphans
      left=$(it_running_count)
      [ "$left" = 0 ] || echo "Warning: $left containers did not stop (started outside compose). The next claim needs ADOPT=1." >&2
    fi
    warn_env_local "Note: .env.local still has *_DIR lines. Remove the ones that pointed at worktrees:"
    rm -rf "$CLAIM_DIR"; echo "released: ${owner:-<no key>}"
    ;;
  *) sed -n '2,22p' "$0"; exit 2 ;;
esac
