#!/usr/bin/env bash
# docker compose for this environment's project, with the same settings the other scripts use (scripts/lib.sh).
# Usage: IT_KEY=<key> scripts/dc.sh <compose args>     for example: scripts/dc.sh --profile money up -d --wait
set -euo pipefail
. "$(dirname "$0")/lib.sh"
require_claim
dcall "$@"
