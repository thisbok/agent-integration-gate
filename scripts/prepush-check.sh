#!/usr/bin/env bash
# Pre-push check. Confirms that a gate result is still valid at push time. It does not replace the gate.
#  1. Uncommitted changes
#  2. The target branch moved ahead (rebase onto it and run the gate again). A failed fetch is a FAIL unless OFFLINE=1
#  3. Gate record: the HEAD tree has a record from make gate-record (skipped when only docs changed)
#  4. New migration files (V<n>__*.sql): version collides with, or is not above, the highest on the target branch
#  5. Suspected secrets in added lines, and added key files (*.pem, *.p12, *.jks, *service-account*.json).
#     Prints file:line only. False positives go in <worktree>/.prepush-allow, one "path-regex:line-regex" per line
#  6. Project checks: each executable prepush.d/*.sh in this repository, called with <worktree> <target>
#     (exit 0 ok, 10 WARN, anything else FAIL)
#  7. Changed modules and their tests. TEST=1 runs every test of each changed module and of the modules that depend on it
#     (Maven -pl <modules> -amd, Gradle :<module>:test). A change outside any module (root build file, single-module
#     repository) runs the whole build's tests
# Read-only: never pushes or commits.
# Usage: [TEST=1] [OFFLINE=1] scripts/prepush-check.sh <worktree> [target branch=develop]
set -uo pipefail
. "$(dirname "$0")/lib.sh"
W="${1:?worktree path}"; T="${2:-develop}"; TEST="${TEST:-0}"
W="$(cd "$W" 2>/dev/null && pwd)" || { echo "no such worktree: $1" >&2; exit 2; }
git -C "$W" rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repository: $W" >&2; exit 2; }
fail=0; warn=0
ok()   { echo "  ok    $*"; }
bad()  { echo "  FAIL  $*"; fail=$((fail+1)); }
note() { echo "  WARN  $*"; warn=$((warn+1)); }

echo "[prepush] $(basename "$W") ($(git -C "$W" branch --show-current)) -> $T"
if ! git -C "$W" fetch -q origin "$T" 2>/dev/null; then
  if [ "${OFFLINE:-0}" = 1 ]; then note "offline: comparing with origin/$T as of $(git -C "$W" log -1 --format=%cr "origin/$T" 2>/dev/null || echo '?')"
  else bad "fetch failed; cannot tell whether origin/$T moved (OFFLINE=1 to accept the local copy)"; fi
fi
git -C "$W" rev-parse -q --verify "origin/$T" >/dev/null || { echo "  no target branch: origin/$T" >&2; exit 2; }
changed=$(git -C "$W" diff --name-only "origin/$T...HEAD")

# 1
n=$(git -C "$W" status --porcelain | wc -l | tr -d ' ')
[ "$n" = 0 ] && ok "worktree clean" || bad "$n uncommitted changes"

# 2
behind=$(git -C "$W" rev-list --count "HEAD..origin/$T")
ahead=$(git -C "$W" rev-list --count "origin/$T..HEAD")
[ "$ahead" = 0 ] && note "no commits ahead of origin/$T"
if [ "$behind" = 0 ]; then ok "on top of origin/$T (ahead $ahead)"
else bad "origin/$T is $behind commits ahead; rebase onto it and run the gate again"; fi

# 3
code_changed=$(echo "$changed" | grep -vE '(^|/)docs/|\.md$|^$' || true)
tree=$(git -C "$W" rev-parse 'HEAD^{tree}')
if [ -z "$code_changed" ]; then ok "only docs changed; no gate record needed"
elif [ -d "$GATE_DIR/$tree" ]; then ok "gate record for tree ${tree:0:9} ($(sed -n 's/^recorded=//p' "$GATE_DIR/$tree/meta"))"
else bad "no gate record for HEAD tree ${tree:0:9}; run the gate and make gate-record on this commit"; fi

# 4
added=$(git -C "$W" diff --name-only --diff-filter=A "origin/$T...HEAD" | grep -E '/V[0-9][0-9._]*__[^/]*\.sql$' || true)
if [ -z "$added" ]; then ok "no new migrations"; else
  ver() { local b; b=$(basename "$1"); b=${b#V}; echo "${b%%__*}" | tr _ .; }
  dups=$(for f in $added; do ver "$f"; done | sort | uniq -d)
  [ -z "$dups" ] || bad "migration versions repeated within this branch: $(echo "$dups" | tr '\n' ' ')"
  for f in $added; do
    d=$(dirname "$f"); b=$(basename "$f"); v=$(ver "$f")
    top=$(git -C "$W" ls-tree --name-only "origin/$T" "$d/" 2>/dev/null | grep -E '/V[0-9][0-9._]*__' | while read -r x; do ver "$x"; done | sort -V | tail -1)
    if [ -z "$top" ]; then ok "migration $b (first in $d)"
    elif [ "$(printf '%s\n%s\n' "$v" "$top" | sort -V | tail -1)" = "$v" ] && [ "$v" != "$top" ]; then ok "migration $b (above $top)"
    else bad "migration $b: version $v is not above the highest on origin/$T ($top); renumber"; fi
  done
fi

# 5
allow="$W/.prepush-allow"
hits=$(git -C "$W" diff -U0 "origin/$T...HEAD" -- . ':(exclude)*.md' \
  | awk '/^\+\+\+ /{f=substr($0,7); next} /^@@/{split($3,a,","); l=substr(a[1],2)+0; next}
         /^\+/{ s=tolower($0); if (s ~ /(password|passwd|secret|token|api[_-]?key|private[_-]?key|webhook)[a-z0-9_.-]*["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']?[^[:space:]$<{][^[:space:]]{5,}/ || $0 ~ /BEGIN [A-Z ]*PRIVATE KEY/) print f":"l":"substr($0,2); l++ }' \
  | while IFS= read -r h; do
      p=${h%%:*}; rest=${h#*:}; ln=${rest%%:*}; text=${rest#*:}; allowed=0
      if [ -f "$allow" ]; then
        while IFS= read -r rule; do
          [ -n "$rule" ] && [ "${rule#\#}" = "$rule" ] || continue   # skip blanks and comments (no case: bash 3.2 misparses it inside $(...))
          if echo "$p" | grep -qE "^(${rule%%:*})$" && echo "$text" | grep -qE "${rule#*:}"; then allowed=1; break; fi
        done < "$allow"
      fi
      [ "$allowed" = 1 ] || echo "$p:$ln"
    done)
keyfiles=$(git -C "$W" diff --name-only --diff-filter=A "origin/$T...HEAD" | grep -iE '\.(pem|p12|pfx|jks|keystore)$|service-account.*\.json$' || true)
if [ -z "$hits$keyfiles" ]; then ok "no suspected secrets"; else
  [ -z "$hits" ] || bad "suspected secrets at $(echo "$hits" | wc -l | tr -d ' ') places; check by hand, allow false positives in .prepush-allow: $(echo "$hits" | head -5 | tr '\n' ' ')"
  [ -z "$keyfiles" ] || bad "key files added: $(echo "$keyfiles" | tr '\n' ' ')"
fi

# 6
for hook in "$ROOT"/prepush.d/*.sh; do
  [ -x "$hook" ] || continue
  out=$("$hook" "$W" "$T" 2>&1); rc=$?
  case "$rc" in 0) ok "$(basename "$hook")${out:+: $out}" ;; 10) note "$(basename "$hook"): $out" ;; *) bad "$(basename "$hook"): $out" ;; esac
done

# 7
mods=""; whole=0
for p in $code_changed; do
  m=${p%%/*}
  if [ "$m" != "$p" ] && { [ -f "$W/$m/pom.xml" ] || [ -f "$W/$m/build.gradle" ] || [ -f "$W/$m/build.gradle.kts" ]; }; then mods="$mods$m"$'\n'
  else whole=1; fi
done
mods=$(printf '%s' "$mods" | sort -u)
if [ -z "$code_changed" ]; then ok "no build changes"; else
  gradle=0; [ -x "$W/gradlew" ] && gradle=1
  if [ "$whole" = 1 ] || [ -z "$mods" ]; then
    scope="whole build (a change outside any module)"
    if [ "$gradle" = 1 ]; then cmd="./gradlew --offline -q test"; else cmd="mvn -o -q test"; fi
  else
    scope="modules $(echo "$mods" | tr '\n' ' ')and their dependents"
    if [ "$gradle" = 1 ]; then cmd="./gradlew --offline -q $(echo "$mods" | sed 's/.*/:&:test/' | tr '\n' ' ')"
    else cmd="mvn -o -q -pl $(echo "$mods" | paste -sd, -) -amd test"; fi
  fi
  echo "  tests: $scope"
  if [ "$TEST" = 1 ]; then
    echo "  running: $cmd"
    log="$(mktemp -t prepush-test.XXXXXX)"
    if (cd "$W" && eval "$cmd") >"$log" 2>&1; then ok "tests passed"
    else bad "tests failed; log $log"; grep -E "Tests run:.*(Failures: [1-9]|Errors: [1-9])|FAILED|What went wrong" "$log" | head -8 | sed 's/^/        /'; fi
  else
    note "tests not run; rerun with TEST=1, or: (cd $W && $cmd)"
  fi
fi

echo "[prepush] FAIL $fail / WARN $warn"
[ "$fail" = 0 ]
