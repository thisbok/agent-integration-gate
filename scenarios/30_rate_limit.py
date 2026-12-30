"""A key over its tier's limit is refused, by whichever gateway it reaches, until the minute ends.

The counter lives in Redis under ratelimit:{accessKey}:{minute}, so gateways behind one load balancer count
together: the limit is per key, not per gateway instance.
"""
import time

TITLE = "Rate limit: requests over the tier's limit get 429 from every gateway; other keys are not affected"
NEEDS = []


def run(sc):
    limit = sc.targets["rate_limits"]["BASIC"]
    created = sc.call(sc.up[0], "POST", "/api/v1/api-keys",
                      body={"clientId": f"rl-{sc.run_id}", "rateLimitTier": "BASIC", "description": "rate limit scenario"})
    sc.check("create a BASIC key through the gateway", created.status, 200)
    data = (created.json or {}).get("data", {})
    sc.ok("the new key comes with its secret", bool(data.get("accessKey")) and bool(data.get("secret")), f"got {sorted(data)}")
    sc.keys["limited"] = {"access_key": data["accessKey"], "secret": data["secret"]}
    sc.ok("redis reachable", sc.redis is not None, "no redis at the configured address")

    # The counter starts again when the minute changes: do not start a run that could straddle it.
    left = 60 - int(time.time()) % 60
    if left < 15:
        time.sleep(left + 1)
    minute = int(time.time()) // 60

    for used in range(1, limit + 1):
        module = sc.up[(used - 1) % len(sc.up)]
        response = sc.call(module, "GET", "/api/v1/api-keys", key="limited")
        sc.check(f"request {used} of {limit} passes ({module})", response.status, 200)
        sc.check(f"request {used}: limit header", response.header("x-ratelimit-limit"), str(limit))
        sc.check(f"request {used}: remaining header", response.header("x-ratelimit-remaining"), str(limit - used))

    for module in sc.up:
        idem = sc.new_key()
        response = sc.call(module, "GET", "/api/v1/api-keys", key="limited", idempotency_key=idem)
        sc.check(f"{module}: over the limit is 429", response.status, 429)
        sc.check(f"{module}: error message", response.error, "Rate limit exceeded")
        sc.check(f"{module}: remaining header", response.header("x-ratelimit-remaining"), "0")
        retry_after = response.header("retry-after") or ""
        sc.ok(f"{module}: retry-after is the time left in the minute", retry_after.isdigit() and 1 <= int(retry_after) <= 60, f"retry-after {retry_after!r}")
        sc.check(f"{module}: the refused request took no idempotency key",
                 sc.redis.command("GET", f"idempotency:{data['accessKey']}:{idem}"), None)

    counter = f"ratelimit:{data['accessKey']}:{minute}"
    sc.check("one counter for all gateways, refused requests included", sc.redis.command("GET", counter), str(limit + len(sc.up)))
    ttl = sc.redis.command("TTL", counter)
    sc.ok("the counter expires", isinstance(ttl, int) and 0 < ttl <= 60, f"ttl {ttl!r}")

    for module in sc.up:
        other = sc.call(module, "GET", "/api/v1/api-keys")
        sc.check(f"{module}: another key is not affected", other.status, 200)
        sc.check(f"{module}: that key has its own tier's limit", other.header("x-ratelimit-limit"), str(sc.targets["rate_limits"]["PREMIUM"]))
