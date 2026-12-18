#!/usr/bin/env bash
# Tests for this repository's scripts. No docker: docker-dependent paths (code-check, gate-record) are covered by
# checking what they refuse; everything else runs against throwaway git repositories in a temporary directory.
# Usage: tests/run.sh      (also: make test). Exit 1 on any failure.
set -uo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/agig-test.XXXXXX")"; trap 'rm -rf "$T"' EXIT
pass=0; failn=0
ok()  { pass=$((pass+1)); }
no()  { failn=$((failn+1)); echo "FAIL: $*"; }
expect_rc()  { local want=$1; shift; local name=$1; shift; "$@" >"$T/out" 2>&1; local rc=$?; [ "$rc" = "$want" ] && ok || { no "$name: exit $rc, want $want"; sed 's/^/    /' "$T/out"; }; }
expect_out() { local name=$1 pat=$2; grep -qE -- "$pat" "$T/out" && ok || { no "$name: output lacks /$pat/"; sed 's/^/    /' "$T/out"; }; }
expect_not() { local name=$1 pat=$2; grep -qE -- "$pat" "$T/out" && { no "$name: output has /$pat/"; sed 's/^/    /' "$T/out"; } || ok; }

# A private copy of the gate, so tests can write .env without touching the real checkout.
G="$T/gate"; mkdir -p "$G"; cp -R "$SRC/scripts" "$SRC/services.example.json" "$G/"
export IT_STATE_DIR="$T/state" IT_PROJECT="agt-test-$$"
gc() { git -c user.name=t -c user.email=t@example.com "$@"; }

echo "== claim"
expect_rc 0 "claim a"        env IT_KEY=a "$G/scripts/claim.sh" claim
expect_rc 3 "claim b busy"   env IT_KEY=b "$G/scripts/claim.sh" claim
expect_rc 3 "check b"        env IT_KEY=b "$G/scripts/claim.sh" check
expect_rc 0 "check a"        env IT_KEY=a "$G/scripts/claim.sh" check
expect_rc 3 "memo bypass gone" env IT_KEY=b IT_CLAIM_OK="$IT_STATE_DIR/claim" "$G/scripts/claim.sh" check
expect_rc 3 "release b"      env IT_KEY=b "$G/scripts/claim.sh" release
expect_rc 0 "who"            "$G/scripts/claim.sh" who; expect_out "who shows idle" "idle [0-9]+ min"
(sleep 2; IT_KEY=a "$G/scripts/claim.sh" release >/dev/null) &
expect_rc 0 "wait hands over" env IT_KEY=b WAIT=1 WAIT_MAX=60 "$G/scripts/claim.sh" claim; wait
expect_rc 0 "release b"      env IT_KEY=b "$G/scripts/claim.sh" release
expect_rc 2 "bad key"        env IT_KEY='a b' "$G/scripts/claim.sh" claim
mkdir -p "$IT_STATE_DIR/claim.tmp.999"   # leftover of an interrupted claim
expect_rc 0 "interrupted claim leftover does not block" env IT_KEY=c "$G/scripts/claim.sh" claim
expect_rc 0 "release c"      env IT_KEY=c "$G/scripts/claim.sh" release
wins=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
  rm -rf "$IT_STATE_DIR/claim"
  IT_KEY=x "$G/scripts/claim.sh" claim >/dev/null 2>&1 & p1=$!
  IT_KEY=y "$G/scripts/claim.sh" claim >/dev/null 2>&1 & p2=$!
  r=0; wait $p1 || r=$((r+1)); wait $p2 || r=$((r+1)); [ "$r" = 1 ] && wins=$((wins+1))
done
[ "$wins" = 10 ] && ok || no "race: exactly one winner in $wins of 10 rounds"
rm -rf "$IT_STATE_DIR/claim"
expect_rc 3 "code-check refuses without claim" env IT_KEY=z "$G/scripts/code-check.sh"
expect_rc 3 "gate-record refuses without claim" env IT_KEY=z "$G/scripts/gate-record.sh"

echo "== env precedence"
printf 'IT_PROJECT=from-dotenv\nAPP_DIR=../app\n' > "$G/.env"
cat > "$T/show.sh" <<EOF
. "$G/scripts/lib.sh"; echo "project=\$IT_PROJECT dirs=\$DIR_VARS"
EOF
expect_rc 0 "caller wins" env IT_PROJECT=from-caller bash "$T/show.sh"; expect_out "caller wins" "project=from-caller"
expect_rc 0 ".env applies" env -u IT_PROJECT bash "$T/show.sh"; expect_out ".env applies" "project=from-dotenv dirs=APP_DIR"
printf 'IT_PROJECT=from-local\n' > "$G/.env.local"
expect_rc 0 ".env.local over .env" env -u IT_PROJECT bash "$T/show.sh"; expect_out ".env.local over .env" "project=from-local"
rm -f "$G/.env" "$G/.env.local"

echo "== scope"
S="$G/scripts/scope.py"
expect_rc 0 "contract web-api" python3 "$S" --kind contract web-api; expect_out "derived caller edge" "start:.*ledger"
expect_rc 0 "contract ledger" python3 "$S" --kind contract ledger
expect_out "scenario needs are started" "start:.*auth-service"; expect_out "contract scenarios" 'S=".*deposit.*withdraw'
expect_rc 0 "auth tag" python3 "$S" auth-service; expect_out "auth cases" "--kind auth"
expect_rc 0 "schema implies contract" python3 "$S" --kind schema ledger; expect_out "schema" "make reset"; expect_out "schema+contract" "start:.*payment-adapter"
expect_rc 2 "unknown changed service" python3 "$S" nope
python3 - "$T/badmap.json" <<'EOF'
import json, sys; json.dump({"services": {"a": {"repo": "r", "calls": ["typo"]}}}, open(sys.argv[1], "w"))
EOF
expect_rc 1 "unknown name in calls" python3 "$S" --map "$T/badmap.json" a; expect_out "names the typo" "a.calls -> typo"

echo "== prepush"
R="$T/repo"; mkdir -p "$R" && cd "$R" && git init -q --bare origin.git && git clone -q origin.git w 2>/dev/null && cd w || exit 1
git checkout -q -b develop
mkdir -p svc/src/main/resources/db/migration docs; echo '<project/>' > pom.xml; echo '<project/>' > svc/pom.xml
touch svc/src/main/resources/db/migration/V13__a.sql; echo a > svc/a.txt; echo d > docs/x.md
gc add -A && gc commit -qm init && git push -q origin develop
W="$R/w"; PP="$G/scripts/prepush-check.sh"
git checkout -q -b docs-only; echo more >> docs/x.md; gc commit -qam docs
expect_rc 0 "docs only passes" "$PP" "$W" develop; expect_out "docs only" "only docs changed"
git checkout -q develop; git checkout -q -b feat
touch svc/src/main/resources/db/migration/V12__old.sql
pw=pass; pw="${pw}word"   # split so this file does not trip public-scan
printf 'a: 1\n\n\ndb:\n  %s: "S3cretValue99"\n' "$pw" > svc/src/main/resources/application.yml
touch svc/server.pem; sed -i.bak 's/project/project v2/' pom.xml && rm pom.xml.bak
gc add -A && gc commit -qm feat
expect_rc 1 "feature fails" "$PP" "$W" develop
expect_out "out-of-order migration" "V12__old.sql: version 12 is not above.*13"
expect_out "secret is FAIL, line counts blanks" "FAIL  suspected secrets.*application.yml:5"
expect_out "key file" "key files added: svc/server.pem"
expect_out "root build file runs whole build" "whole build"
expect_out "no gate record" "no gate record for HEAD tree"
expect_out "dependents" "whole build"
printf 'svc/src/main/resources/application.yml:S3cretValue99\n' > .prepush-allow; gc add -A; gc commit -qm allow
expect_rc 1 "allowlist" "$PP" "$W" develop; expect_not "allowlisted secret" "suspected secrets"
tree=$(git rev-parse 'HEAD^{tree}'); mkdir -p "$IT_STATE_DIR/gate/$tree"; echo "recorded=now" > "$IT_STATE_DIR/gate/$tree/meta"
expect_rc 1 "record found" "$PP" "$W" develop; expect_out "record found" "gate record for tree"
git checkout -q -b dup develop; touch svc/src/main/resources/db/migration/V14__x.sql svc/src/main/resources/db/migration/V14__y.sql
gc add -A; gc commit -qm dup
expect_rc 1 "dup within branch" "$PP" "$W" develop; expect_out "dup within branch" "repeated within this branch: 14"
git checkout -q -b modonly develop; echo b >> svc/a.txt; gc commit -qam mod
expect_rc 1 "module change" "$PP" "$W" develop; expect_out "module dependents" "-pl svc -amd"
git remote set-url origin "$R/nowhere.git"
expect_rc 1 "fetch failure is FAIL" "$PP" "$W" develop; expect_out "fetch failure" "FAIL  fetch failed"
OFFLINE=1 "$PP" "$W" develop >"$T/out" 2>&1; expect_out "OFFLINE=1 warns" "WARN  offline"
cd "$SRC" || exit 1

echo "== install-hook"
expect_rc 0 "install" "$G/scripts/install-hook.sh" "$W"; [ -x "$R/origin.git/../w/.git/hooks/pre-push" ] && ok || no "hook not installed"
printf '#!/bin/sh\n' > "$W/.git/hooks/pre-push"
expect_rc 1 "foreign hook kept" "$G/scripts/install-hook.sh" "$W"

echo "== public-scan"
P="$T/pub"; mkdir -p "$P"; cp -R "$G/scripts" "$P/"; printf 'megacorp\n' > "$P/.public-denylist"
printf '# megacorp\n' > "$P/public-denylist.example"
a=AK; x=xo; e=ey   # fixtures are assembled at run time so this file does not trip public-scan
printf 'k = %sIAIOSFODNN7EXAMPLE\nt = %sxb-1234567890-abcdef\nauth "%sJhbGciOiJIUzI1NiJ9.%sJzdWIiOiIxIn0.x"\npath C:\\\\Users\\\\jdoe\\\\x\nok line\n' "$a" "$x" "$e" "$e" > "$P/leak.txt"
expect_rc 1 "scan finds" "$P/scripts/public-scan.sh" "$P"
expect_out "example denylist scanned" "public-denylist.example:1"; expect_out "aws key" "leak.txt:1"
expect_out "slack token" "leak.txt:2"; expect_out "jwt" "leak.txt:3"; expect_out "windows home" "leak.txt:4"
expect_not "values never printed" "AKIA|xoxb|eyJ"

echo "== repository"
expect_rc 0 "i18n structure matches" python3 "$SRC/scripts/i18n-check.py"
if command -v shellcheck >/dev/null; then expect_rc 0 "shellcheck" shellcheck -S warning "$SRC"/scripts/*.sh "$SRC"/tests/run.sh
else echo "(shellcheck not installed; skipped)"; fi

echo "== $pass passed, $failn failed"
[ "$failn" = 0 ]
