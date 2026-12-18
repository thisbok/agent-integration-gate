#!/usr/bin/env bash
# Record that the gate ran for the code that is running now. prepush (and the pre-push hook) refuses a push
# whose tree has no record, so "ran the gate, then committed again, then pushed" fails.
#
# The record is keyed by the git tree hash of each app container's commit, so amending only the commit message
# keeps the record, and any change to the content needs a new gate run.
# Refuses unless code-check passes and at least one test report was written during this claim.
#
# Usage: make gate-record K=<key> [S="<services that must be running>"]
#   IT_REPORT_DIR  where the project's runners write reports (default report/ in this repository)
#   Record: $IT_STATE_DIR/gate/<tree>/  (code-check.md, copies of the reports, meta)
set -uo pipefail
. "$(dirname "$0")/lib.sh"
require_claim
report_dir="${IT_REPORT_DIR:-$ROOT/report}"
cc="$("$ROOT/scripts/code-check.sh")"; rc=$?
echo "$cc"
[ "$rc" = 0 ] || { echo "gate-record: code-check failed; nothing recorded" >&2; exit 1; }

since=$(cat "$CLAIM_DIR/since")
reports=""
for f in "$report_dir"/*; do
  [ -f "$f" ] && [ "$(mtime "$f")" -ge "$since" ] && reports="$reports $f"
done
[ -n "$reports" ] || { echo "gate-record: no report in $report_dir was written during this claim; run the tests first" >&2; exit 1; }

n=0
while read -r cname; do
  [ -n "$cname" ] || continue
  img=$(docker inspect -f '{{.Config.Image}}' "$cname"); case "$img" in "$IT_PROJECT"/*) ;; *) continue ;; esac
  repo=$(docker image inspect -f '{{index .Config.Labels "it.repo"}}' "$img")
  commit=$(docker image inspect -f '{{index .Config.Labels "it.commit"}}' "$img")
  tree=$(git -C "$repo" rev-parse "$commit^{tree}")
  dir="$GATE_DIR/$tree"; [ -d "$dir" ] && [ -f "$dir/.key-$IT_KEY" ] && continue
  mkdir -p "$dir"
  printf '%s\n' "$cc" > "$dir/code-check.md"
  for f in $reports; do cp "$f" "$dir/"; done
  printf 'key=%s\nrepo=%s\ncommit=%s\nrecorded=%s\n' "$IT_KEY" "$repo" "$commit" "$(date '+%Y-%m-%d %H:%M:%S')" > "$dir/meta"
  touch "$dir/.key-$IT_KEY"
  echo "recorded: $(basename "$repo") ${commit:0:9} (tree ${tree:0:9})"; n=$((n+1))
done < <(docker ps --filter "label=com.docker.compose.project=$IT_PROJECT" --format '{{.Names}}' | sort)
echo "gate-record: $n repositories recorded"
