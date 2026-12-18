#!/usr/bin/env bash
# Pre-publish scan: strings that identify a company, product, person, or infrastructure, and suspected secrets
# (docs/PUBLISHING.md). Prints file:line and the rule name only, never the matched value.
#
# Usage: scripts/public-scan.sh [directory=repository root]
#   Denylist: .public-denylist (never committed, because the list itself names what must stay private).
#   One regex per line, # for comments. See public-denylist.example for the format.
#   public-denylist.example is committed, so it is scanned like every other file.
# Exit codes: 0 nothing found, 1 matches found, 2 no denylist
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; DIR="${1:-$ROOT}"
DENY="${PUBLIC_DENYLIST:-$ROOT/.public-denylist}"
[ -f "$DENY" ] || { echo "no denylist: $DENY (copy public-denylist.example and fill it in)" >&2; exit 2; }

files=$(cd "$DIR" && { git ls-files --cached --others --exclude-standard 2>/dev/null || find . -type f; } \
  | grep -vE '(^|/)\.git/|(^|/)\.public-denylist$' | sort -u)
hits=0
scan() { # $1 rule name, $2 regex (grep -E, case-insensitive), $3 optional regex removed from each line before re-testing
  local out; out=$(cd "$DIR" && echo "$files" | tr '\n' '\0' | xargs -0 grep -nIiE -e "$2" -- 2>/dev/null \
    | { if [ -n "${3:-}" ]; then sed -E "s/$3//g" | grep -iE -e "$2"; else cat; fi; } | cut -d: -f1,2)
  [ -z "$out" ] && return
  echo "[$1]"; echo "$out" | sed 's/^/  /'; hits=$((hits + $(echo "$out" | wc -l)))
}

n=0
while IFS= read -r pat; do
  case "$pat" in ''|\#*) continue ;; esac
  n=$((n+1)); scan "denylist #$n" "$pat"
done < "$DENY"
scan "home directory path" '/(Users|home)/[a-z0-9._-]+/|[a-z]:\\\\users\\\\'
scan "private IP" '(^|[^0-9.])(10\.[0-9]{1,3}|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}'
scan "email" '[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}' '[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)*example\.(com|org|net)'   # RFC 2606 example domains are allowed
scan "suspected secret" '(password|passwd|secret|token|api[_-]?key|private[_-]?key)[a-z0-9_.-]*["'"'"']?[[:space:]]*[:=]?[[:space:]]*["'"'"'][A-Za-z0-9+/_.-]{12,}|(password|passwd|secret|token|api[_-]?key|private[_-]?key)[a-z0-9_.-]*[[:space:]]*[:=][[:space:]]*[A-Za-z0-9+/_.-]{12,}'
scan "token prefix" 'AKIA[0-9A-Z]{16}|xox[abprs]-[0-9a-z-]{10,}|gh[pousr]_[A-Za-z0-9]{30,}|eyJ[A-Za-z0-9_-]{10,}\.eyJ'
scan "private key" 'BEGIN [A-Z ]*PRIVATE KEY'

echo "[public-scan] $(echo "$files" | grep -c .) files, $hits matching lines"
[ "$hits" = 0 ]
