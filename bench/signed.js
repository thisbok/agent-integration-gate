// k6 load script: signed GET /api/v1/api-keys, a fresh idempotency key on every request.
//   MODE=rate  RATE=<rps>   fixed arrival rate (latency under a load every gateway can carry)
//   MODE=max   VUS=<n>      closed loop, as fast as the gateway answers (throughput)
import http from 'k6/http';
import crypto from 'k6/crypto';
import { check } from 'k6';

const BASE = __ENV.BASE || 'http://127.0.0.1:19080';
const ACCESS_KEY = 'test-access-key-002';
const SECRET = 'AES_ENCRYPTED_SECRET_KEY_002';
const PATH = '/api/v1/api-keys';
const RUN = __ENV.RUN || String(Date.now());
const DURATION = __ENV.DURATION || '30s';

export const options = {
  summaryTrendStats: ['avg', 'med', 'p(90)', 'p(99)', 'p(99.9)', 'max'],
  scenarios: {
    load: __ENV.MODE === 'max'
      ? { executor: 'constant-vus', vus: Number(__ENV.VUS || 64), duration: DURATION }
      : { executor: 'constant-arrival-rate', rate: Number(__ENV.RATE || 1000), timeUnit: '1s', duration: DURATION,
          preAllocatedVUs: 200, maxVUs: 2000 },
  },
};

export default function () {
  const idempotencyKey = `bench-${RUN}-${__VU}-${__ITER}`;
  const signedDate = new Date().toISOString().slice(0, 19) + '+00:00';
  // METHOD, PATH, CANONICAL_QUERY, IDEMPOTENCY_KEY, sha256(body) (empty: no body), TIMESTAMP
  const data = ['GET', PATH, '', idempotencyKey, '', signedDate].join('\n');
  const signature = crypto.hmac('sha256', SECRET, data, 'hex');
  const authorization = `algorithm=HmacSHA256, access-key=${ACCESS_KEY}, signed-date=${signedDate}, signature=${signature}, idempotency-key=${idempotencyKey}`;
  const response = http.get(BASE + PATH, { headers: { Authorization: authorization } });
  check(response, { 'status 200': (r) => r.status === 200 });
}

export function handleSummary(data) {
  const d = data.metrics.http_req_duration.values;
  const checks = data.metrics.checks ? data.metrics.checks.values : { passes: 0, fails: 0 };
  const out = {
    requests: data.metrics.http_reqs.values.count,
    rps: data.metrics.http_reqs.values.rate,
    ok: checks.passes,
    failed: checks.fails,
    dropped: data.metrics.dropped_iterations ? data.metrics.dropped_iterations.values.count : 0,
    ms: { avg: d.avg, p50: d.med, p90: d['p(90)'], p99: d['p(99)'], p999: d['p(99.9)'], max: d.max },
  };
  return { stdout: JSON.stringify(out) + '\n' };
}
