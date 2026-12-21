#!/usr/bin/env bash
# Benchmark the three gateways one at a time under the same limits.
#   bench/run.sh [gateways...]        default: java kotlin rust
# Env: BENCH_CPUS (2), BENCH_MEMORY (1g), RATE (1000), VUS (64), DURATION (30s), WARMUP (20s)
# Needs: docker compose, k6, and the images from `make build`. Writes bench/results.jsonl and bench/results.md.
set -euo pipefail
cd "$(dirname "$0")"
command -v k6 >/dev/null || { echo "k6 is not installed (brew install k6)" >&2; exit 1; }

GATEWAYS=("$@"); [ ${#GATEWAYS[@]} -gt 0 ] || GATEWAYS=(java kotlin rust)
export BENCH_CPUS="${BENCH_CPUS:-2}" BENCH_MEMORY="${BENCH_MEMORY:-1g}"
RATE="${RATE:-1000}" VUS="${VUS:-64}" DURATION="${DURATION:-30s}" WARMUP="${WARMUP:-20s}"
BASE=http://127.0.0.1:19080
OUT=results.jsonl
: > "$OUT"

compose() { docker compose -f docker-compose.yml "$@"; }
memory_mib() {  # container memory right now, in MiB
  docker stats --no-stream --format '{{.MemUsage}}' "$1" | awk '{v=$1; if (v ~ /GiB/) {sub(/GiB/,"",v); print v*1024} else {sub(/MiB/,"",v); print v}}'
}
trap 'compose --profile java --profile kotlin --profile rust down -v >/dev/null 2>&1 || true' EXIT

compose up -d --wait redis kafka upstream >/dev/null 2>&1
for name in "${GATEWAYS[@]}"; do
  service="gateway-$name"; container="gwbench-$service-1"
  echo "== $service (cpus $BENCH_CPUS, memory $BENCH_MEMORY)" >&2
  started=$(python3 -c 'import time; print(time.time())')
  compose --profile "$name" up -d "$service" >/dev/null 2>&1
  health=/actuator/health; [ "$name" = rust ] && health=/health
  until curl -fsS -o /dev/null "$BASE$health" 2>/dev/null; do sleep 0.05; done
  startup=$(python3 -c "import time; print(round(time.time() - $started, 2))")
  idle=$(memory_mib "$container")

  k6 run --quiet -e MODE=max -e VUS=32 -e DURATION="$WARMUP" -e RUN="w$name" -e BASE="$BASE" signed.js >/dev/null
  rate=$(k6 run --quiet -e MODE=rate -e RATE="$RATE" -e DURATION="$DURATION" -e RUN="r$name" -e BASE="$BASE" signed.js | tail -1)
  max=$(k6 run --quiet -e MODE=max -e VUS="$VUS" -e DURATION="$DURATION" -e RUN="m$name" -e BASE="$BASE" signed.js | tail -1)
  loaded=$(memory_mib "$container")

  printf '{"gateway":"%s","startup_s":%s,"idle_mib":%s,"loaded_mib":%s,"rate":%s,"max":%s}\n' \
    "$name" "$startup" "$idle" "$loaded" "$rate" "$max" >> "$OUT"
  compose --profile "$name" rm -sf "$service" >/dev/null 2>&1
done

python3 - "$OUT" "$RATE" "$VUS" "$DURATION" "$BENCH_CPUS" "$BENCH_MEMORY" <<'PY' | tee results.md
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
rate, vus, duration, cpus, memory = sys.argv[2:7]
print(f"Signed `GET /api/v1/api-keys`, each gateway limited to {cpus} CPUs and {memory}, {duration} per measurement.\n")
print(f"| gateway | start (s) | memory idle / after load (MiB) | p50 / p99 / p99.9 at {rate} req/s (ms) | max req/s ({vus} connections) | p99 at max (ms) | errors |")
print("| --- | ---: | ---: | ---: | ---: | ---: | ---: |")
for r in rows:
    a, m = r["rate"], r["max"]
    errors = a["failed"] + m["failed"] + a["dropped"]
    print(f"| {r['gateway']} | {r['startup_s']} | {r['idle_mib']:.0f} / {r['loaded_mib']:.0f} | "
          f"{a['ms']['p50']:.2f} / {a['ms']['p99']:.2f} / {a['ms']['p999']:.2f} | {m['rps']:.0f} | {m['ms']['p99']:.2f} | {errors} |")
PY
