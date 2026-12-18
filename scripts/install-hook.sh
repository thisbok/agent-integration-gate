#!/usr/bin/env bash
# Install a git pre-push hook in a service repository. The hook runs prepush-check.sh, so a push without a
# gate record fails for agents and humans alike, not only where the rules are read.
# Hooks live in the repository's common git dir, so one install covers every worktree of that repository.
# The target branch comes from `git config gate.target` (default develop).
#
# Usage: make install-hook W=<repo or worktree>
set -euo pipefail
GATE="$(cd "$(dirname "$0")/.." && pwd)"
W="${1:?repo path}"
hooks="$(cd "$W" && cd "$(git rev-parse --git-common-dir)" && pwd)/hooks"
mkdir -p "$hooks"
if [ -f "$hooks/pre-push" ] && ! grep -q 'agent-integration-gate' "$hooks/pre-push"; then
  echo "A different pre-push hook already exists: $hooks/pre-push. Not overwritten; call $GATE/scripts/prepush-check.sh from it." >&2; exit 1
fi
cat > "$hooks/pre-push" <<EOF
#!/bin/sh
# agent-integration-gate: refuse the push unless prepush-check passes
exec "$GATE/scripts/prepush-check.sh" "\$(git rev-parse --show-toplevel)" "\$(git config gate.target || echo develop)"
EOF
chmod +x "$hooks/pre-push"
echo "installed: $hooks/pre-push"
