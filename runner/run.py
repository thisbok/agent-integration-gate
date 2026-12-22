#!/usr/bin/env python3
"""Gateway test runner (docs/TEST-MODEL.md): smoke, API cases, scenarios.

    runner/run.py smoke [--module <module>]
    runner/run.py api-test [--module <module>] [--kind <kind>] [--strict] [--baseline report/baseline-<target>.md]
    runner/run.py scenarios [<name> ...]
    runner/run.py inventory            rebuild catalog/inventory.tsv from the gateways' route configuration

A module is one gateway implementation (gateway-java, gateway-kotlin, gateway-rust). All of them run the same
case file, cases/api-gateway.yaml, because they are meant to behave the same. Besides PASS/FAIL per module the
case report has a parity section: every case where two modules answered differently, whatever the expectation says.

A module that is not running is SKIP (allowed only for services absent from the environment, AGENTS.md 1.2).
Exit code 1 when anything FAILs, or with --baseline when there is a new FAIL.
"""
import argparse
import importlib.util
import json
import re
import sys
import tomllib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gw  # noqa: E402

ROOT = gw.ROOT


# --- inventory: API list taken from code (TEST-MODEL.md section 1) ---------------------------------------------

def repo_dirs():
    """*_DIR values from .env and .env.local, as absolute paths."""
    env = {}
    for name in (".env", ".env.local"):
        path = ROOT / name
        if path.exists():
            for line in path.read_text().splitlines():
                key, sep, value = line.partition("=")
                if sep and not key.startswith("#"):
                    env[key.strip()] = value.strip()
    return {key: (ROOT / value).resolve() for key, value in env.items() if key.endswith("_DIR")}


# module -> (repository variable, route configuration inside that repository)
ROUTE_SOURCES = {
    "gateway-java": ("GATEWAY_DIR", "backend/api-gateway/src/main/resources/application.yml"),
    "gateway-kotlin": ("GATEWAY_KOTLIN_DIR", "src/main/resources/application.yml"),
    "gateway-rust": ("GATEWAY_RUST_DIR", "config/gateway.toml"),
}


def spring_routes(text):
    """(route id, path pattern, auth) from spring.cloud.gateway.routes, read without a YAML parser."""
    routes, current = [], None
    for line in text.splitlines():
        found = re.match(r"\s+- id: (\S+)", line)
        if found:
            current = {"id": found.group(1), "paths": [], "auth": "open"}
            routes.append(current)
        elif current and (found := re.match(r"\s+- Path=(\S+)", line)):
            current["paths"] += found.group(1).split(",")
        elif current and "name: ApiKeyAuthenticationFilter" in line:
            current["auth"] = "signed"
        elif re.match(r"\s{0,6}httpclient:", line):
            current = None
    return [(r["id"], path, r["auth"]) for r in routes for path in r["paths"]]


def toml_routes(text):
    """The same triples from the [[routes]] tables of the axum gateway's gateway.toml."""
    return [(r["id"], r["path"], "signed" if r.get("auth") else "open") for r in tomllib.loads(text).get("routes", [])]


def routes_of(path):
    return (toml_routes if path.suffix == ".toml" else spring_routes)(path.read_text())


def build_inventory():
    dirs = repo_dirs()
    files = {m: dirs[var] / rel for m, (var, rel) in ROUTE_SOURCES.items() if var in dirs}
    per_module = {m: routes_of(path) for m, path in files.items() if path.exists()}
    reference = per_module.get(gw.TARGETS["reference"]) or next(iter(per_module.values()))
    differing = [m for m, routes in per_module.items() if routes != reference]
    rows = [("ANY", path, auth, route) for route, path, auth in reference]
    # Endpoints of the gateways themselves; these follow each stack's conventions
    rows += [("ANY", "/fallback/api-key-service", "open", "(gateway, spring)"), ("ANY", "/fallback/analytics-service", "open", "(gateway, spring)"),
             ("GET", "/actuator/health", "open", "(gateway, spring)"), ("GET", "/health", "open", "(gateway, axum)")]
    return rows, differing


def write_inventory():
    rows, differing = build_inventory()
    path = ROOT / "catalog" / "inventory.tsv"
    path.parent.mkdir(exist_ok=True)
    path.write_text("method\tpath\tauth\troute\n" + "".join("\t".join(row) + "\n" for row in rows))
    print(f"{path.relative_to(ROOT)}: {len(rows)} entries")
    if differing:
        print(f"FAIL route definitions differ from {gw.TARGETS['reference']}: {' '.join(differing)}")
        return 1
    return 0


def inventory_match(rows, path):
    for _, pattern, _, _ in rows:
        if pattern.endswith("/**"):
            prefix = pattern[:-3]
            if path == prefix or path.startswith(prefix + "/"):
                return pattern
        elif path == pattern:
            return pattern
    return None


# --- cases -------------------------------------------------------------------------------------------------

def fill(value, module, idem):
    if isinstance(value, str):
        return value.replace("{{run}}", gw.RUN_ID).replace("{{module}}", module).replace("{{idem}}", idem)
    if isinstance(value, dict):
        return {fill(k, module, idem): fill(v, module, idem) for k, v in value.items()}
    if isinstance(value, list):
        return [fill(v, module, idem) for v in value]
    return value


def send_case(module, case, index):
    """Send the request a case describes. Returns (response, context for the checks)."""
    method, _, target = case["endpoint"].partition(" ")
    idem = f"it-{gw.RUN_ID}-{module}-{index}"
    request = fill(case.get("request", {}), module, idem)
    path = fill(request.get("path", target), module, idem)
    query = request.get("query")
    body = request.get("body")
    if "body_bytes" in request:  # a body of this many bytes, for size limits
        body = "x" * request["body_bytes"]
    body_text = "" if body is None else body if isinstance(body, str) else json.dumps(body, ensure_ascii=False, separators=(",", ":"))
    headers = dict(request.get("headers", {}))
    if body is not None and "Content-Type" not in headers:
        headers["Content-Type"] = "application/json"

    key = gw.TARGETS["keys"].get(request.get("as", ""))
    if "authorization" in request:
        headers["Authorization"] = request["authorization"]
    elif key:
        signed_body = request["signed_body"] if "signed_body" in request else body_text
        headers["Authorization"] = gw.authorization(
            key, method, path, request.get("signed_query", query), signed_body, idem,
            signed_date=request.get("signed_date") or gw.now_iso(request.get("signed_date_offset", 0)),
            algorithm=request.get("algorithm", "HmacSHA256"),
            secret=request.get("secret"),
            omit=request.get("omit", ()),
        )
    url = gw.module_url(module) + path + ("?" + query if query else "")
    response = None
    for _ in range(request.get("times", 1)):
        response = gw.http(method, url, headers=headers, body=body_text if body is not None else None, chunked=request.get("chunked", False))
    return response, {"idem": idem, "access_key": key["access_key"] if key else None}


def dig(data, dotted):
    for part in dotted.split("."):
        if isinstance(data, list) and part.isdigit() and int(part) < len(data):
            data = data[int(part)]
        elif isinstance(data, dict) and part in data:
            data = data[part]
        else:
            return None
    return data


def check_case(response, expect, context, redis, module):
    """List of mismatches; empty means the case passed. May contain a single ("SKIP", reason)."""
    if response is None:
        return ["no response (connection failed)"]
    problems = []
    expect = fill(expect, module, context["idem"])
    if "http" in expect and response.status != expect["http"]:
        problems.append(f"http {response.status}, expected {expect['http']}")
    if "error" in expect and response.error != expect["error"]:
        problems.append(f"errorMessage {response.error!r}, expected {expect['error']!r}")
    if "error_prefix" in expect and not (response.error or "").startswith(expect["error_prefix"]):
        problems.append(f"errorMessage {response.error!r}, expected to start with {expect['error_prefix']!r}")
    for dotted, wanted in expect.get("json", {}).items():
        actual = dig(response.json, dotted)
        if wanted == "exists":
            if actual is None:
                problems.append(f"{dotted} is missing")
        elif actual != wanted:
            problems.append(f"{dotted} = {actual!r}, expected {wanted!r}")
    for name, wanted in expect.get("headers", {}).items():
        actual = response.header(name)
        if (wanted == "present" and not actual) or (wanted == "absent" and actual) or (wanted not in ("present", "absent") and actual != wanted):
            problems.append(f"header {name} = {actual!r}, expected {wanted}")
    # Beyond the response: what the gateway left in Redis
    for key, fields in expect.get("redis", {}).items():
        if redis is None:
            problems.append("redis is not reachable, cannot check " + key)
            continue
        key = key.replace("{{access_key}}", context["access_key"] or "")
        if fields == "absent":
            if redis.command("EXISTS", key):
                problems.append(f"redis {key} exists, expected none")
            continue
        value = redis.wait_json(key, lambda v: all(v.get(f) == w for f, w in fields.items()))
        if value is None:
            problems.append(f"redis {key} is missing")
        else:
            problems += [f"redis {key}.{f} = {value.get(f)!r}, expected {w!r}" for f, w in fields.items() if value.get(f) != w]
    return problems


def answer_of(response):
    """What a client sees, for comparing implementations."""
    if response is None:
        return "no response"
    data = response.json
    if isinstance(data, dict) and "errorMessage" in data:
        # Timestamps make the tolerance message differ by a second between two calls
        message = re.sub(r"[0-9]+s \(allowed", "Ns (allowed", str(data["errorMessage"]))
        return f"{response.status} {message}"
    return f"{response.status}"


def api_test(args):
    spec = json.loads((ROOT / "cases" / "api-gateway.yaml").read_text())
    cases = [c for c in spec["cases"] if not args.kind or c["kind"] == args.kind]
    report = gw.Report("latest.md", "API cases", ["module", "endpoint", "kind", "name", "result", "detail"])
    redis = gw.redis_or_none()
    answers = {}
    modules = gw.modules_up(args.module)

    for module, up in modules:
        for index, case in enumerate(cases):
            if "stacks" in case and gw.stack_name(module) not in case["stacks"]:
                continue  # an endpoint of another stack's own surface, not something this module is meant to have
            cells = [module, case["endpoint"], case["kind"], case["name"]]
            if not up:
                report.add(*cells, "SKIP", "module is not running")
                continue
            response, context = send_case(module, case, index)
            answers.setdefault((case["endpoint"], case["kind"], case["name"]), {})[module] = answer_of(response)
            problems = check_case(response, case["expect"], context, redis, module)
            if problems:
                report.add(*cells, "FAIL", "; ".join(problems))
            elif "issue" in case:
                report.add(*cells, "ISSUE", case["issue"])
            else:
                report.add(*cells, "PASS", "")

    # Parity: the same request, answered differently by two implementations
    differing = [(case, by_module) for case, by_module in answers.items() if len(set(by_module.values())) > 1]
    report.notes.append(f"modules: {', '.join(m + ('' if up else ' (not running)') for m, up in modules)}")
    report.notes.append(f"parity: {len(answers) - len(differing)} of {len(answers)} cases answered the same by every running module")
    for (endpoint, kind, name), by_module in differing:
        report.notes.append(f"PARITY DIFF {endpoint} [{kind}] {name}: " + ", ".join(f"{m}={a}" for m, a in by_module.items()))

    # Inventory: APIs without a case, and cases for APIs that are gone
    rows, route_diff = build_inventory()
    used = set()
    stale = []
    for case in spec["cases"]:
        path = case.get("request", {}).get("path", case["endpoint"].partition(" ")[2]).split("?")[0]
        pattern = inventory_match(rows, path)
        if pattern:
            used.add(pattern)
        elif case["kind"] != "notfound":
            stale.append(case["name"])
    uncovered = [row[1] for row in rows if row[1] not in used]
    report.notes.append(f"inventory: {len(rows)} entries, without a case: {', '.join(uncovered) or 'none'}; cases for a missing API: {', '.join(stale) or 'none'}")
    if route_diff:
        report.notes.append(f"ROUTE DIFF: route definitions differ from {gw.TARGETS['reference']}: {' '.join(route_diff)}")

    new_fail = None
    if args.baseline:
        baseline = gw.parse_report(args.baseline)
        reference = gw.TARGETS["reference"]
        new_fail = []
        for row in report.rows:
            if row[4] != "FAIL":
                continue
            # A module that did not exist on the target branch is measured against the reference module there
            before = baseline.get(tuple(row[:4]), baseline.get((reference, *row[1:4])))
            if before in ("PASS", "ISSUE"):
                new_fail.append(" / ".join(row[:4]))
        report.notes.append(f"new FAIL vs {Path(args.baseline).name}: {len(new_fail)}" + "".join(f"; {n}" for n in new_fail))

    path = report.write()
    print(f"api-test: {report.summary()}   parity diffs: {len(differing)}   report: {path.relative_to(ROOT)}")
    for note in report.notes:
        if note.startswith(("PARITY DIFF", "ROUTE DIFF", "new FAIL")):
            print("  " + note)
    for row in report.rows:
        if row[4] == "FAIL":
            print(f"  FAIL {row[0]} {row[1]} [{row[2]}] {row[3]}: {row[5]}")
    failed = report.count("FAIL") > 0 or bool(route_diff) or (args.strict and (uncovered or stale))
    if new_fail is not None:
        failed = bool(new_fail) or bool(route_diff)
    return 1 if failed else 0


# --- smoke -------------------------------------------------------------------------------------------------

def smoke(args):
    report = gw.Report("smoke.md", "Smoke", ["module", "check", "result", "detail"])

    def record(module, name, ok, detail="", known=False):
        report.add(module, name, "PASS" if ok else "KNOWN" if known else "FAIL", "" if ok else detail)

    redis = gw.redis_or_none()
    record("environment", "redis answers PING", redis is not None, f"nothing at {gw.TARGETS['redis']}")
    upstream = gw.http("GET", gw.TARGETS["upstream"] + "/actuator/health", timeout=5)
    record("environment", "api-key-service health", upstream is not None and upstream.status == 200, "no answer")
    broker = gw.kafka_find("api-gateway-request-logs", "\0", seconds=3)
    record("environment", "kafka broker reachable", broker != "unavailable", "no broker in this environment (request logs fall back to the gateway's own log)", known=True)

    for module, up in gw.modules_up(args.module):
        if not up:
            report.add(module, "running", "SKIP", "module is not running")
            continue
        base = gw.module_url(module)
        conventions = gw.stack(module)
        health = gw.http("GET", base + conventions["health"])
        body = (health.json if health else None) or {}
        record(module, "health is ok", health is not None and health.status == 200 and conventions["healthy"](body),
               f"{health.status if health else 'no answer'} {health.body[:200] if health else ''}")
        record(module, "health sees redis", conventions["redis_ok"](body), f"health body: {health.body[:200] if health else ''}")
        reach = gw.http("GET", base + "/api/v1/api-keys-test/access/" + gw.TARGETS["keys"]["key2"]["access_key"])
        record(module, "reaches api-key-service through the open route", reach is not None and reach.status == 200,
               f"{reach.status if reach else 'no answer'}")
        missing = gw.http("GET", base + "/no-such-route")
        record(module, "unknown path is 404 JSON", missing is not None and missing.status == 404 and missing.error is not None,
               f"{missing.status if missing else 'no answer'}")
        fallback = gw.http("GET", base + "/internal/api/v1/analytics/ping")
        record(module, "a route whose upstream is absent answers 503", fallback is not None and fallback.status == 503, f"{fallback.status if fallback else 'no answer'}")

    path = report.write()
    print(f"smoke: {report.summary()}   report: {path.relative_to(ROOT)}")
    for row in report.rows:
        if row[2] in ("FAIL", "KNOWN", "SKIP"):
            print(f"  {row[2]} {row[0]}: {row[1]} {row[3]}")
    return 1 if report.count("FAIL") else 0


# --- scenarios ---------------------------------------------------------------------------------------------

class Stop(Exception):
    pass


class Scenario:
    """Helpers a scenario gets as `sc` (docs/TEST-MODEL.md section 4)."""

    def __init__(self, name, report, up):
        self.name, self.report, self.up = name, report, up
        self.run_id = gw.RUN_ID
        self.keys = gw.TARGETS["keys"]
        self.targets = gw.TARGETS
        self.redis = gw.redis_or_none()
        self.counter = 0

    def _row(self, step, result, detail=""):
        self.report.add(self.name, step, result, detail)

    def check(self, step, actual, expected):
        if actual != expected:
            self._row(step, "FAIL", f"{actual!r}, expected {expected!r}")
            raise Stop()
        self._row(step, "PASS")

    def ok(self, step, condition, detail=""):
        if not condition:
            self._row(step, "FAIL", detail)
            raise Stop()
        self._row(step, "PASS")

    def issue(self, step, actual, current, description):
        """Pin a known problem to what the system does now. FAILs once somebody fixes it."""
        if actual != current:
            self._row(step, "FAIL", f"{actual!r}; the pinned behaviour was {current!r}. Fixed? Then remove the issue: {description}")
            raise Stop()
        self._row(step, "ISSUE", description)

    def note(self, description):
        self._row("note", "NOTE", description)

    def skip(self, step, reason):
        self._row(step, "SKIP", reason)

    def new_key(self):
        self.counter += 1
        return f"sc-{self.run_id}-{self.name}-{self.counter}"

    def call(self, module, method, path, key="key2", body=None, idempotency_key=None, query=None, headers=None):
        idempotency_key = idempotency_key or self.new_key()
        body_text = "" if body is None else json.dumps(body, ensure_ascii=False, separators=(",", ":"))
        all_headers = {"Authorization": gw.authorization(self.keys[key], method, path, query, body_text, idempotency_key)}
        if body is not None:
            all_headers["Content-Type"] = "application/json"
        all_headers.update(headers or {})
        url = gw.module_url(module) + path + ("?" + query if query else "")
        response = gw.http(method, url, headers=all_headers, body=body_text if body is not None else None)
        if response is None:
            self._row(f"{module} {method} {path}", "FAIL", "no response")
            raise Stop()
        return response

    def upstream_requests(self, clear=False):
        """Requests the api-key-service double received, or None against the real service."""
        response = gw.http("DELETE" if clear else "GET", gw.TARGETS["upstream"] + "/__admin/requests")
        if response is None or response.status != 200 or not isinstance(response.json, dict):
            return None
        return response.json.get("requests")

    def kafka_find(self, topic, needle):
        return gw.kafka_find(topic, needle)


def scenarios(args):
    report = gw.Report("scenarios.md", "Scenarios", ["scenario", "step", "result", "detail"])
    up = [m for m, running in gw.modules_up() if running]
    files = sorted((ROOT / "scenarios").glob("[0-9][0-9]_*.py"))
    wanted = set(args.names)
    unknown = wanted - {f.stem.split("_", 1)[1] for f in files}
    if unknown:
        raise SystemExit(f"unknown scenario: {' '.join(sorted(unknown))}")
    ran = []
    for file in files:
        name = file.stem.split("_", 1)[1]
        if wanted and name not in wanted:
            continue
        spec = importlib.util.spec_from_file_location(file.stem, file)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        missing = [m for m in getattr(module, "NEEDS", []) if m not in up]
        if missing or not up:
            report.add(name, "start", "SKIP", f"not running: {' '.join(missing) or 'every gateway'}")
            continue
        ran.append(name)
        try:
            module.run(Scenario(name, report, up))
        except Stop:
            pass
    report.notes.append(f"gateways running: {', '.join(up) or 'none'}")
    report.notes.append(f"ran: {' '.join(ran) or 'none'}")
    path = report.write()
    print(f"scenarios: {report.summary()} (ran: {' '.join(ran) or 'none'})   report: {path.relative_to(ROOT)}")
    for row in report.rows:
        if row[2] in ("FAIL", "ISSUE", "SKIP"):
            print(f"  {row[2]} {row[0]}: {row[1]} {row[3]}")
    return 1 if report.count("FAIL") else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("smoke")
    one.add_argument("--module")
    one = commands.add_parser("api-test")
    one.add_argument("--module")
    one.add_argument("--kind")
    one.add_argument("--strict", action="store_true")
    one.add_argument("--baseline")
    one = commands.add_parser("scenarios")
    one.add_argument("names", nargs="*")
    commands.add_parser("inventory")
    args = parser.parse_args()
    return {"smoke": smoke, "api-test": api_test, "scenarios": scenarios, "inventory": lambda _: write_inventory()}[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
