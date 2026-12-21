"""Two gateway implementations sharing one Redis must read each other's records.

This is what makes a gradual replacement (some instances Java, some Kotlin or Rust, behind one load balancer) safe:
an idempotency key seen by one implementation must be refused by the others, and an API key cached by one must
be usable by the others without another call to api-key-service.
"""
import itertools

TITLE = "Interop over shared Redis: idempotency keys and the API key cache across implementations"
NEEDS = []


def run(sc):
    if len(sc.up) < 2:
        sc.skip("pairs", f"needs two gateways, running: {' '.join(sc.up)}")
        return
    key = sc.keys["key2"]
    cache_key = f"api_key:{key['access_key']}"
    sc.ok("redis reachable", sc.redis is not None, "no redis at the configured address")

    for first, second in itertools.permutations(sc.up, 2):
        idem = sc.new_key()
        sc.check(f"{first} accepts a new idempotency key", sc.call(first, "GET", "/api/v1/api-keys", idempotency_key=idem).status, 200)
        refused = sc.call(second, "GET", "/api/v1/api-keys", idempotency_key=idem)
        sc.check(f"{second} refuses the key {first} already saw", refused.status, 409)

        # Cache written by one, read by the other
        sc.redis.command("DEL", cache_key)
        sc.check(f"{first} repopulates the api key cache", sc.call(first, "GET", "/api/v1/api-keys").status, 200)
        written = sc.redis.command("GET", cache_key)
        sc.ok(f"{first} wrote the cache entry", written is not None, "no cache entry")
        calls_before = sc.upstream_requests(clear=True)
        sc.check(f"{second} authenticates from {first}'s cache entry", sc.call(second, "GET", "/api/v1/api-keys").status, 200)
        sc.check(f"{second} left {first}'s cache entry as it was", sc.redis.command("GET", cache_key), written)
        if calls_before is None:
            sc.note(f"{second}: cannot see api-key-service's request log against the real service; cache use is inferred from the unchanged entry")
        else:
            lookups = [r for r in sc.upstream_requests() if "/access/" in r["path"]]
            sc.check(f"{second} did not look the key up again", len(lookups), 0)
