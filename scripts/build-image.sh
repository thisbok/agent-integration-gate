#!/usr/bin/env bash
# Build an app image with provenance labels. code-check uses the labels to confirm that a running container
# is the current commit of its repository.
#
# Usage: IT_KEY=<key> scripts/build-image.sh <app> <repo dir> [Dockerfile path inside the repo, default Dockerfile]
#   Image tag: $IT_PROJECT/<app>:local
#   Labels: it.repo (absolute repo root), it.commit (HEAD), it.context, it.dirty, it.fresh, it.key
#
# Build context (IT_BUILD_CONTEXT):
#   git (default)  the context is `git archive HEAD`. Only committed content can enter the image, so uncommitted
#                  edits and stale gitignored build output (target/, build/) cannot leak in. The Dockerfile must
#                  build the artifact itself (multi-stage build).
#   worktree       the context is the working tree, for Dockerfiles that COPY an artifact built outside docker.
#                  git cannot see gitignored artifacts, so the caller must state that it just built them from HEAD
#                  with IT_ARTIFACT_FRESH=1. Without it the image is labelled it.fresh=0 and code-check FAILs.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
require_claim
app="${1:?app name}"; repo="$(repo_root "${2:?repo dir}")" || { echo "not a git repository: $2" >&2; exit 2; }
[ -n "$repo" ] || { echo "not a git repository: $2" >&2; exit 2; }
dockerfile="${3:-Dockerfile}"; mode="${IT_BUILD_CONTEXT:-git}"
commit="$(git -C "$repo" rev-parse HEAD)"
dirty=0; [ -z "$(git -C "$repo" status --porcelain)" ] || dirty=1
labels=(--label "it.repo=$repo" --label "it.commit=$commit" --label "it.context=$mode" --label "it.key=${IT_KEY:-}")
echo "[build] $app <- $repo ($(git -C "$repo" rev-parse --abbrev-ref HEAD) ${commit:0:9}, context $mode)"
case "$mode" in
  git)
    [ "$dirty" = 0 ] || echo "[build] $app: uncommitted changes are NOT in this image (context is HEAD)" >&2
    git -C "$repo" archive --format=tar HEAD | docker build -q -f "$dockerfile" -t "$IT_PROJECT/$app:local" \
      "${labels[@]}" --label "it.dirty=0" --label "it.fresh=1" - ;;
  worktree)
    [ "$dirty" = 0 ] || echo "[build] $app: uncommitted changes are mixed in (code-check will FAIL)" >&2
    docker build -q -f "$repo/$dockerfile" -t "$IT_PROJECT/$app:local" \
      "${labels[@]}" --label "it.dirty=$dirty" --label "it.fresh=${IT_ARTIFACT_FRESH:-0}" "$repo" ;;
  *) echo "IT_BUILD_CONTEXT must be git or worktree: $mode" >&2; exit 2 ;;
esac
