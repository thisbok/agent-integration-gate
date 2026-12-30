"""Shared pieces of the gateway test runner: request signing, HTTP, Redis, Kafka peek, reports.

Standard library only. The signing here is a third, independent implementation of the gateway's HMAC scheme
(the others are the Java original and the Kotlin/Rust ports), so a case that passes proves the gateway agrees
with a client written from the documentation, not with itself.
"""
import hashlib
import hmac
import http.client as httpclient
import json
import os
import socket
import subprocess
import time
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parent.parent
REPORT_DIR = Path(os.environ.get("IT_REPORT_DIR", ROOT / "report"))
TARGETS = json.loads((ROOT / "targets.json").read_text())
RUN_ID = uuid.uuid4().hex[:10]

DIGESTS = {"HmacSHA256": hashlib.sha256, "HmacSHA384": hashlib.sha384, "HmacSHA512": hashlib.sha512,
           "HmacSHA1": hashlib.sha1, "HmacMD5": hashlib.md5}


# --- signing -----------------------------------------------------------------------------------------------

def canonical_query(query):
    """b=2&a=1 -> a=1&b=2. A repeated key keeps its last value."""
    if not query:
        return ""
    params = {}
    pairs = query.split("&")
    while pairs and pairs[-1] == "":
        pairs.pop()
    for pair in pairs:
        key, _, value = pair.partition("=")
        params[key] = value
    return "&".join(f"{k}={params[k]}" for k in sorted(params))


def sign(method, path, query, body, idempotency_key, signed_date, secret, algorithm="HmacSHA256"):
    """Signature over METHOD, PATH, CANONICAL_QUERY, IDEMPOTENCY_KEY, sha256(body), TIMESTAMP joined by newlines.
    path and query are the decoded forms. The body is hashed as sent: the runner sends compact JSON, which the
    gateway's JSON normalization leaves unchanged."""
    body_hash = hashlib.sha256(body.encode()).hexdigest() if body else ""
    data = "\n".join([method, path, canonical_query(query), idempotency_key, body_hash, signed_date])
    return hmac.new(secret.encode(), data.encode(), DIGESTS[algorithm]).hexdigest()


def now_iso(offset_seconds=0):
    stamp = datetime.now(timezone(timedelta(hours=9))) + timedelta(seconds=offset_seconds)
    return stamp.isoformat(timespec="seconds")


def authorization(key, method, path, query, body, idempotency_key, signed_date=None, algorithm="HmacSHA256",
                  secret=None, omit=()):
    signed_date = signed_date or now_iso()
    signature = sign(method, unquote(path), unquote(query) if query else query, body, idempotency_key, signed_date,
                     secret or key["secret"], algorithm)
    fields = [("algorithm", algorithm), ("access-key", key["access_key"]), ("signed-date", signed_date),
              ("signature", signature), ("idempotency-key", idempotency_key)]
    return ", ".join(f"{name}={value}" for name, value in fields if name not in omit)


# --- HTTP --------------------------------------------------------------------------------------------------

class Response:
    def __init__(self, status, headers, body):
        self.status, self.headers, self.body = status, headers, body

    @property
    def json(self):
        try:
            return json.loads(self.body)
        except ValueError:
            return None

    @property
    def error(self):
        data = self.json
        return data.get("errorMessage") if isinstance(data, dict) else None

    def header(self, name):
        return self.headers.get(name.lower())


def http(method, url, headers=None, body=None, chunked=False, timeout=15):
    """One request. Returns Response, or None when nothing is listening."""
    parts = urlsplit(url)
    target = parts.path + ("?" + parts.query if parts.query else "")
    conn = httpclient.HTTPConnection(parts.hostname, parts.port, timeout=timeout)
    try:
        data = body.encode() if isinstance(body, str) else body
        if chunked and data is not None:
            conn.request(method, target, body=iter([data]), headers=headers or {}, encode_chunked=True)
        else:
            conn.request(method, target, body=data, headers=headers or {})
        res = conn.getresponse()
        return Response(res.status, {k.lower(): v for k, v in res.getheaders()}, res.read().decode("utf-8", "replace"))
    except (ConnectionError, socket.timeout, OSError):
        return None
    finally:
        conn.close()


def module_url(module):
    return TARGETS["modules"][module]["url"]


# What differs between the stacks the gateways are built on. Behaviour on the routes is the same for all of
# them; the operational surface (health endpoint, where a route's fallback comes from) follows each stack.
STACKS = {
    "spring": {"health": "/actuator/health", "healthy": lambda body: body.get("status") == "UP",
               "redis_ok": lambda body: body.get("components", {}).get("redis", {}).get("status") == "UP"},
    "axum": {"health": "/health", "healthy": lambda body: body.get("status") == "ok",
             "redis_ok": lambda body: body.get("checks", {}).get("redis") == "ok"},
}


def stack_name(module):
    return TARGETS["modules"][module].get("stack", "spring")


def stack(module):
    return STACKS[stack_name(module)]


def is_up(module):
    res = http("GET", module_url(module) + stack(module)["health"], timeout=3)
    return res is not None and res.status in (200, 503)


def modules_up(only=None):
    names = [only] if only else list(TARGETS["modules"])
    unknown = [n for n in names if n not in TARGETS["modules"]]
    if unknown:
        raise SystemExit(f"unknown module: {' '.join(unknown)} (known: {' '.join(TARGETS['modules'])})")
    return [(name, is_up(name)) for name in names]


# --- Redis (RESP2, just enough to look at what the gateway stored) -----------------------------------------------

class Redis:
    def __init__(self):
        cfg = TARGETS["redis"]
        self.sock = socket.create_connection((cfg["host"], cfg["port"]), timeout=3)
        self.file = self.sock.makefile("rb")

    def command(self, *args):
        out = b"*%d\r\n" % len(args)
        for arg in args:
            raw = str(arg).encode()
            out += b"$%d\r\n%s\r\n" % (len(raw), raw)
        self.sock.sendall(out)
        return self._read()

    def _read(self):
        line = self.file.readline().rstrip(b"\r\n")
        kind, rest = line[:1], line[1:]
        if kind == b"+":
            return rest.decode()
        if kind == b"-":
            raise RuntimeError(rest.decode())
        if kind == b":":
            return int(rest)
        if kind == b"$":
            size = int(rest)
            if size < 0:
                return None
            data = self.file.read(size + 2)[:-2]
            return data.decode("utf-8", "replace")
        if kind == b"*":
            return [self._read() for _ in range(int(rest))]
        raise RuntimeError(f"unexpected reply: {line!r}")

    def get_json(self, key):
        value = self.command("GET", key)
        return json.loads(value) if value else None

    def wait_json(self, key, predicate, seconds=3.0):
        """The gateway writes some keys after the response has gone out, so poll briefly."""
        deadline = time.time() + seconds
        value = None
        while time.time() < deadline:
            value = self.get_json(key)
            if value is not None and predicate(value):
                return value
            time.sleep(0.05)
        return value


def redis_or_none():
    try:
        client = Redis()
        client.command("PING")
        return client
    except OSError:
        return None


# --- Kafka (peek through the broker container; no consumer group is committed) ---------------------------------

def kafka_find(topic, needle, seconds=8):
    """Line of `topic` that contains `needle`, read from the beginning without joining the consumers.
    Returns None when the line is not there, and the string "unavailable" when there is no broker to ask."""
    project = os.environ.get("IT_PROJECT", "gw")
    cmd = ["docker", "compose", "-p", project, "exec", "-T", "kafka", "/opt/kafka/bin/kafka-console-consumer.sh",
           "--bootstrap-server", "localhost:9092", "--topic", topic, "--from-beginning",
           "--timeout-ms", str(seconds * 1000), "--property", "print.key=true", "--property", "print.headers=true"]
    try:
        out = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=seconds + 30)
    except (OSError, subprocess.TimeoutExpired):
        return "unavailable"
    if out.returncode != 0 and not out.stdout:
        return "unavailable"
    return next((line for line in out.stdout.splitlines() if needle in line), None)


# --- reports -----------------------------------------------------------------------------------------------

class Report:
    """One line per case or step, so comparing two runs is a diff (docs/TEST-MODEL.md 4.1)."""

    def __init__(self, name, title, columns):
        self.path = REPORT_DIR / name
        self.title, self.columns, self.rows, self.notes = title, columns, [], []

    def add(self, *cells):
        self.rows.append([str(c).replace("|", "\\|").replace("\n", " ") for c in cells])

    def count(self, result):
        return sum(1 for row in self.rows if row[-2] == result)

    def summary(self):
        return " ".join(f"{r} {self.count(r)}" for r in ("PASS", "FAIL", "ISSUE", "SKIP", "KNOWN") if self.count(r) or r in ("PASS", "FAIL"))

    def write(self):
        REPORT_DIR.mkdir(parents=True, exist_ok=True)
        lines = [f"# {self.title}", "", f"run {RUN_ID} at {datetime.now().isoformat(timespec='seconds')}", ""]
        lines += [f"- {note}" for note in self.notes] + ([""] if self.notes else [])
        lines += ["| " + " | ".join(self.columns) + " |", "| " + " | ".join("---" for _ in self.columns) + " |"]
        lines += ["| " + " | ".join(row) + " |" for row in self.rows]
        lines += ["", f"result: {self.summary()}", ""]
        self.path.write_text("\n".join(lines))
        return self.path


def parse_report(path):
    """{(module, endpoint, kind, name): result} from a report written by Report."""
    rows = {}
    for line in Path(path).read_text().splitlines():
        if not line.startswith("| gateway-"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split(" | ")]
        if len(cells) >= 5:
            rows[tuple(cells[:4])] = cells[4]
    return rows
