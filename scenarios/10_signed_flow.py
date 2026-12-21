"""A signed write, followed past the response: Redis records, the request log on Kafka, and a resend."""

TITLE = "Signed request: proxied, idempotency record completed and kept, API key cached, request log published, resend rejected"
NEEDS = []


def run(sc):
    key = sc.keys["key2"]
    for module in sc.up:
        idem = sc.new_key()
        request_id = f"sc-{sc.run_id}-{module}"
        body = {"clientId": f"sc-{sc.run_id}", "description": "signed flow"}
        first = sc.call(module, "POST", "/api/v1/api-keys", body=body, idempotency_key=idem, headers={"X-Request-ID": request_id})
        sc.check(f"{module}: create is 200", first.status, 200)
        sc.check(f"{module}: api-key-service saw the body", (first.json or {}).get("data", {}).get("clientId"), body["clientId"])
        sc.check(f"{module}: request id echoed", first.header("x-request-id"), request_id)

        sc.ok(f"{module}: redis reachable", sc.redis is not None, "no redis at the configured address")
        record = sc.redis.wait_json(f"idempotency:{key['access_key']}:{idem}", lambda r: r.get("status") == "COMPLETED")
        sc.check(f"{module}: idempotency record", (record or {}).get("status"), "COMPLETED")
        sc.check(f"{module}: idempotency record keeps the status code", record.get("response"), "200")
        ttl = sc.redis.command("TTL", f"idempotency:{key['access_key']}:{idem}")
        sc.ok(f"{module}: idempotency record lives about a day", 23 * 3600 < ttl <= 24 * 3600, f"ttl {ttl}")
        cached = sc.redis.get_json(f"api_key:{key['access_key']}")
        sc.check(f"{module}: api key cached with its secret", (cached or {}).get("secret"), key["secret"])
        ttl = sc.redis.command("TTL", f"api_key:{key['access_key']}")
        sc.ok(f"{module}: api key cache expires within the timestamp tolerance", 0 < ttl <= 300, f"ttl {ttl}")

        line = sc.kafka_find("api-gateway-request-logs", request_id)
        if line == "unavailable":
            sc.skip(f"{module}: request log on kafka", "no kafka broker in this environment")
        else:
            sc.ok(f"{module}: request log on kafka", line is not None, "no message with this request id")
            sc.ok(f"{module}: log carries the Java type header", "com.exec.common.dto.ApiGatewayRequestLogDto" in line, line[:200])
            sc.ok(f"{module}: log is keyed by access key", key["access_key"] in line.split("{", 1)[0], line[:200])

        # The same request again, as a client retry or an attacker's replay would send it
        again = sc.call(module, "POST", "/api/v1/api-keys", body=body, idempotency_key=idem)
        sc.check(f"{module}: resend is 409", again.status, 409)
        # The rejected resend must leave the original result alone
        record = sc.redis.wait_json(f"idempotency:{key['access_key']}:{idem}", lambda r: r.get("response") == "409", seconds=0.5)
        sc.check(f"{module}: stored result after a resend", (record or {}).get("response"), "200")

        # A request that fails authentication must not use up the key it names
        spare = sc.new_key()
        forged = dict(sc.keys["key2"], secret="not-the-secret")
        sc.keys["forged"] = forged
        sc.check(f"{module}: forged signature is 401", sc.call(module, "GET", "/api/v1/api-keys", key="forged", idempotency_key=spare).status, 401)
        sc.check(f"{module}: the forged request left no idempotency record", sc.redis.command("EXISTS", f"idempotency:{key['access_key']}:{spare}"), 0)
        sc.check(f"{module}: the key's owner can still use that idempotency key", sc.call(module, "GET", "/api/v1/api-keys", idempotency_key=spare).status, 200)
