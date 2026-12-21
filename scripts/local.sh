#!/usr/bin/env bash
# Run the gateways natively against local test doubles, for a machine without docker.
#
# This is NOT the gate. The gate needs docker compose (real Redis, Kafka, MySQL, api-key-service) and images
# built from committed code (make build / code-check / gate-record). This script starts whatever is already
# built in the working tree, uncommitted edits included, so its result is a development check and is reported
# as "local doubles", never as a gate result. It takes no claim and touches no container.
#
# Usage: scripts/local.sh up        start the doubles and every gateway that has a build, wait until healthy
#        scripts/local.sh down      stop only what `up` started (by recorded process id)
#        scripts/local.sh status    what is running
#   Build first:  (cd $GATEWAY_DIR/backend && gradle :api-gateway:bootJar)     with JDK 17
#                 (cd $GATEWAY_KOTLIN_DIR && ./gradlew bootJar)
#                 (cd $GATEWAY_RUST_DIR && cargo build --release)
#   JAVA=<java 17 binary> overrides the JVM (default: /usr/libexec/java_home -v 17, then java on PATH)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
RUN="$ROOT/.state/local"; mkdir -p "$RUN"
abs() { (cd "$ROOT" && cd "$1" && pwd); }
GW="$(abs "${GATEWAY_DIR:?GATEWAY_DIR is not set in .env}")"
GW_KOTLIN="$(abs "${GATEWAY_KOTLIN_DIR:?GATEWAY_KOTLIN_DIR is not set in .env}")"
GW_RUST="$(abs "${GATEWAY_RUST_DIR:?GATEWAY_RUST_DIR is not set in .env}")"
REDIS_PORT=16379; UPSTREAM_PORT=18081

# Every gateway gets the same settings, the ones docker-compose.yml gives the containers.
gateway_env() {
  cat <<ENV
SPRING_PROFILES_ACTIVE=it
SERVER_PORT=$1
REDIS_HOST=127.0.0.1
REDIS_PORT=$REDIS_PORT
API_KEY_SERVICE_URL=http://127.0.0.1:$UPSTREAM_PORT
ANALYTICS_SERVICE_URL=http://127.0.0.1:18082
KAFKA_SERVERS=127.0.0.1:19092
API_KEY_IP_WHITELIST_ENABLED=true
RATE_LIMIT_BASIC=5
MANAGEMENT_HEALTH_SHOW_DETAILS=always
MANAGEMENT_HEALTH_SHOW_COMPONENTS=always
LOG_PATH=$RUN/logs-$2
LOG_FILE=$RUN/logs-$2/api-gateway.log
ENV
}

# The same settings in the axum gateway's own names
rust_env() {
  cat <<ENV
GATEWAY_SERVER__PORT=$1
GATEWAY_REDIS__HOST=127.0.0.1
GATEWAY_REDIS__PORT=$REDIS_PORT
GATEWAY_UPSTREAMS__API_KEY_SERVICE=http://127.0.0.1:$UPSTREAM_PORT
GATEWAY_UPSTREAMS__ANALYTICS_SERVICE=http://127.0.0.1:18082
GATEWAY_KAFKA__BROKERS=127.0.0.1:19092
GATEWAY_AUTH__IP_WHITELIST=true
GATEWAY_AUTH__RATE_LIMIT__PER_MINUTE__BASIC=5
ENV
}

start() { # name, command...
  local name="$1"; shift
  if [ -f "$RUN/$name.pid" ] && kill -0 "$(cat "$RUN/$name.pid")" 2>/dev/null; then echo "[local] $name already running"; return; fi
  nohup "$@" > "$RUN/$name.log" 2>&1 &
  echo $! > "$RUN/$name.pid"
  echo "[local] $name started (pid $!, log .state/local/$name.log)"
}

start_gateway() { # name, port, command...
  local name="$1" port="$2"; shift 2
  # shellcheck disable=SC2046
  start "$name" env $(gateway_env "$port" "$name") "$@"
}

wait_http() { # name, url
  for _ in $(seq 1 90); do
    if curl -fsS -o /dev/null -m 2 "$2" 2>/dev/null; then echo "[local] $1 is up"; return 0; fi
    if [ -f "$RUN/$1.pid" ] && ! kill -0 "$(cat "$RUN/$1.pid")" 2>/dev/null; then break; fi
    sleep 1
  done
  echo "[local] $1 did NOT come up; last lines of .state/local/$1.log:" >&2; tail -n 15 "$RUN/$1.log" >&2; return 1
}

case "${1:-status}" in
  up)
    java="${JAVA:-$( /usr/libexec/java_home -v 17 2>/dev/null | sed 's|$|/bin/java|' || true)}"; java="${java:-java}"
    start redis python3 "$ROOT/runner/doubles.py" redis $REDIS_PORT
    start api-key-service python3 "$ROOT/runner/doubles.py" api-key-service $UPSTREAM_PORT
    wait_http api-key-service "http://127.0.0.1:$UPSTREAM_PORT/actuator/health"
    failed=0
    jar="$GW/backend/api-gateway/build/libs/api-gateway-1.0.0.jar"
    if [ -f "$jar" ]; then start_gateway gateway-java 18080 "$java" -Xmx384m -jar "$jar"; else echo "[local] gateway-java: no build at $jar, skipped"; fi
    jar="$GW_KOTLIN/build/libs/api-gateway-kotlin-1.0.0.jar"
    if [ -f "$jar" ]; then start_gateway gateway-kotlin 18180 "$java" -Xmx384m -jar "$jar"; else echo "[local] gateway-kotlin: no build at $jar, skipped"; fi
    bin="$GW_RUST/target/release/api-gateway"
    # shellcheck disable=SC2046
    if [ -x "$bin" ]; then start gateway-rust env $(rust_env 18280) "$bin"; else echo "[local] gateway-rust: no build at $bin, skipped"; fi
    for pair in gateway-java:18080 gateway-kotlin:18180 gateway-rust:18280; do
      [ -f "$RUN/${pair%%:*}.pid" ] || continue
      health=/actuator/health; [ "${pair%%:*}" = gateway-rust ] && health=/health
      wait_http "${pair%%:*}" "http://127.0.0.1:${pair##*:}$health" || failed=1
    done
    exit $failed ;;
  down)
    for f in "$RUN"/*.pid; do
      [ -f "$f" ] || continue
      pid=$(cat "$f"); name=$(basename "$f" .pid)
      if kill "$pid" 2>/dev/null; then
        # A JVM takes a while to shut down and keeps its port until then; wait, so the next `up` can bind
        for _ in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
        if kill -0 "$pid" 2>/dev/null; then echo "[local] $name (pid $pid) is still shutting down" >&2; else echo "[local] stopped $name (pid $pid)"; fi
      fi
      rm -f "$f"
    done ;;
  status)
    for f in "$RUN"/*.pid; do
      [ -f "$f" ] || { echo "[local] nothing started"; break; }
      if kill -0 "$(cat "$f")" 2>/dev/null; then echo "$(basename "$f" .pid): running (pid $(cat "$f"))"; else echo "$(basename "$f" .pid): not running"; fi
    done ;;
  *) sed -n '2,16p' "$0"; exit 2 ;;
esac
