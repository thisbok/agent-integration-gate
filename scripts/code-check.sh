#!/usr/bin/env bash
# Check that every running app container was built from the current commit of a repository named by a *_DIR.
# Tests can pass on an image from another worktree or an old commit; that is not a verification of your change.
# Compares the labels written by scripts/build-image.sh with the repositories as they are now.
# App containers are those whose image name starts with $IT_PROJECT/. Other images (database, queue, test doubles) are skipped.
#
# FAIL when: the container was not restarted after a rebuild / no labels / built from a path no *_DIR names /
#            commit differs from HEAD / artifact freshness not asserted (it.fresh=0) / uncommitted changes mixed in
#            (at build time, or now) / a service listed in S is not running
# Usage: make code-check K=<key> [S="<services that must be running>"]   (paste the table into the gate report)
#        Exit 1 when there is any FAIL or no app container is running.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
require_claim
known=""   # repository roots named by the current *_DIR values
for v in $DIR_VARS; do
  d="${!v:-}"; [ -n "$d" ] || continue
  top=$(repo_root "$d") && [ -n "$top" ] && known="$known$top"$'\n'
done
label() { docker image inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null || true; }
fail=0; rows=0; seen=" "
printf '| %-24s | %-24s | %-20s | %-9s | %s |\n' service repo branch commit result
printf '| --- | --- | --- | --- | --- |\n'
while read -r cname; do
  [ -n "$cname" ] || continue
  img=$(docker inspect -f '{{.Config.Image}}' "$cname"); case "$img" in "$IT_PROJECT"/*) ;; *) continue ;; esac
  svc=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$cname"); seen="$seen$svc "
  cid=$(docker inspect -f '{{.Image}}' "$cname"); tid=$(docker image inspect -f '{{.Id}}' "$img" 2>/dev/null || true)
  repo=$(label "$cid" it.repo); commit=$(label "$cid" it.commit); dirty=$(label "$cid" it.dirty); fresh=$(label "$cid" it.fresh)
  branch="-"
  # Check the restart first: once the tag moves, the old image's labels may no longer be readable by id.
  if [ "$cid" != "$tid" ]; then res="FAIL not restarted after rebuild; the tag now points at another image"
  elif [ -z "$repo" ] || [ -z "$commit" ]; then res="FAIL no labels; rebuild with build-image.sh"
  else
    branch=$(git -C "$repo" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")
    head=$(git -C "$repo" rev-parse HEAD 2>/dev/null || true)
    if ! printf '%s' "$known" | grep -qxF "$repo"; then res="FAIL built from a path no *_DIR names"
    elif [ "$head" != "$commit" ]; then res="FAIL repo HEAD (${head:0:9}) differs; rebuild"
    elif [ "$fresh" != 1 ]; then res="FAIL artifact freshness not asserted (IT_ARTIFACT_FRESH); commit unknown"
    elif [ "$dirty" = 1 ]; then res="FAIL built with uncommitted changes"
    elif [ -n "$(git -C "$repo" status --porcelain)" ]; then res="FAIL uncommitted changes since the build"
    else res="ok"; fi
  fi
  [ "$res" = ok ] || fail=$((fail+1)); rows=$((rows+1))
  printf '| %-24s | %-24s | %-20s | %-9s | %s |\n' "$svc" "$(basename "${repo:-?}")" "$branch" "${commit:0:9}" "$res"
done < <(docker ps --filter "label=com.docker.compose.project=$IT_PROJECT" --format '{{.Names}}' | sort)
for s in ${S:-}; do
  case "$seen" in *" $s "*) ;; *) printf '| %-24s | %-24s | %-20s | %-9s | %s |\n' "$s" - - - "FAIL expected service is not running"; fail=$((fail+1)) ;; esac
done
echo
[ "$rows" != 0 ] || { echo "result: no app containers running"; exit 1; }
echo "result: $rows app containers, FAIL $fail"
[ "$fail" = 0 ]
