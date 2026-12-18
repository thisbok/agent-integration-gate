# shellcheck shell=bash disable=SC2034  # sourced: variables are used by the scripts that load it
# Shared functions. Other scripts load this with `. scripts/lib.sh`.
#
# Settings (environment variables). Precedence: caller's environment > .env.local > .env
#   IT_PROJECT    docker compose project name and app image prefix (default it -> images it/<app>:local)
#   IT_STATE_DIR  claim and gate records (default ~/.cache/$IT_PROJECT, shared by every checkout and worktree)
#   IT_KEY        claim key (K=<key> in make)
#   *_DIR         service repositories under test; code-check compares image labels against them

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
_caller_env="$(export -p)"
for f in "$ROOT/.env" "$ROOT/.env.local"; do
  # shellcheck disable=SC1090
  [ -f "$f" ] && { set -a; . "$f"; set +a; }
done
eval "$_caller_env"; unset _caller_env
IT_PROJECT="${IT_PROJECT:-it}"
IT_STATE_DIR="${IT_STATE_DIR:-$HOME/.cache/$IT_PROJECT}"
CLAIM_DIR="$IT_STATE_DIR/claim"
GATE_DIR="$IT_STATE_DIR/gate"
DIR_VARS=""
for f in "$ROOT/.env" "$ROOT/.env.local"; do
  [ -f "$f" ] && DIR_VARS="$DIR_VARS $(sed -nE 's/^([A-Z0-9_]+_DIR)=.*/\1/p' "$f" | tr '\n' ' ')"
done
DIR_VARS="$(printf '%s\n' $DIR_VARS | sort -u | tr '\n' ' ')"

dcall() { (cd "$ROOT" && docker compose -p "$IT_PROJECT" "$@"); }

# Absolute repository root for a *_DIR value; relative paths are resolved against ROOT, not the caller's cwd.
repo_root() { (cd "$ROOT" && git -C "$1" rev-parse --show-toplevel 2>/dev/null); }

claim_key() { cat "$CLAIM_DIR/key" 2>/dev/null || true; }
# GNU first: on Linux `stat -f` means file-system status and prints text instead of failing
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }
fmt_time() { date -r "$1" '+%m-%d %H:%M' 2>/dev/null || date -d "@$1" '+%m-%d %H:%M' 2>/dev/null || echo '?'; }
claim_desc() { # one line: key, start time, age, idle time since last gated command, note
  local k s l n now; k=$(claim_key); s=$(cat "$CLAIM_DIR/since" 2>/dev/null || echo 0)
  l=$(mtime "$CLAIM_DIR/last"); [ "$l" = 0 ] && l=$s; n=$(cat "$CLAIM_DIR/note" 2>/dev/null || true); now=$(date +%s)
  printf "%s (since %s, %s min, idle %s min%s)" "${k:-<no key>}" "$(fmt_time "$s")" "$(( (now - s) / 60 ))" "$(( (now - l) / 60 ))" "${n:+, $n}"
}

# Number of running containers in this compose project
it_running_count() {
  command -v docker >/dev/null 2>&1 || { echo 0; return; }
  docker ps --filter "label=com.docker.compose.project=$IT_PROJECT" -q 2>/dev/null | grep -c . || true
}

# Scripts that change the environment or run tests call this first. Exit 3 when not claimed or the key differs.
# Each call refreshes the heartbeat ($CLAIM_DIR/last), so `make who` shows how long the holder has been idle.
require_claim() {
  if [ ! -d "$CLAIM_DIR" ]; then
    echo "The integration environment is not claimed. Run make claim K=<key> first (make release K=<key> when done, make who to see the holder)." >&2; exit 3
  fi
  if [ -z "${IT_KEY:-}" ] || [ "$IT_KEY" != "$(claim_key)" ]; then
    echo "Another task holds the integration environment: $(claim_desc)" >&2
    echo "Your key: ${IT_KEY:-none, add K=<key> to the command}. To wait: make claim K=<key> WAIT=1. Never release someone else's claim or stop their containers." >&2; exit 3
  fi
  touch "$CLAIM_DIR/last"
}
