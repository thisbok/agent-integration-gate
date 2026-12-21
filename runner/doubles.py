#!/usr/bin/env python3
"""Local test doubles for a machine without docker: an in-memory Redis and a stand-in for api-key-service.

    python3 runner/doubles.py redis <port>
    python3 runner/doubles.py api-key-service <port>

They exist so the same cases and scenarios can run against natively started gateways (make local-up).
They are NOT the integration environment: the gate (make up / code-check / gate-record) needs docker compose
with real Redis, Kafka, MySQL and the real api-key-service. A run against these doubles is reported as such.

The Redis double speaks RESP2 and implements only what the gateways and the runner use:
PING, HELLO (refused, so clients fall back to RESP2), AUTH, SELECT, CLIENT, GET, SET (EX/PX/NX), SETEX, DEL,
EXISTS, INCR, INCRBY, EXPIRE, PEXPIRE, TTL, KEYS, FLUSHDB, INFO, COMMAND.

The api-key-service double answers like the real controller does for the seeded sample keys
(module-core/.../V003__Insert_sample_api_keys.sql), including its error statuses, and records every request
at GET /__admin/requests so a scenario can tell whether a gateway called it or used the cache.
"""
import os
import urllib.parse
import json
import socketserver
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote

# --- Redis ------------------------------------------------------------------------------------------------------

DATA = {}  # key -> (value, expires_at or None)
LOCK = threading.Lock()


def _live(key):
    entry = DATA.get(key)
    if entry and entry[1] is not None and entry[1] <= time.time():
        del DATA[key]
        return None
    return entry


def bulk(value):
    if value is None:
        return b"$-1\r\n"
    raw = value if isinstance(value, bytes) else str(value).encode()
    return b"$%d\r\n%s\r\n" % (len(raw), raw)


def execute(args):
    name = args[0].decode().upper()
    keys = [a.decode() for a in args[1:2]]
    with LOCK:
        if name == "PING":
            return b"+PONG\r\n"
        if name == "HELLO":
            return b"-ERR unknown command 'HELLO'\r\n"
        if name in ("AUTH", "SELECT", "CLIENT", "FLUSHDB") or name == "COMMAND":
            if name == "FLUSHDB":
                DATA.clear()
            return b"+OK\r\n" if name != "COMMAND" else b"*0\r\n"
        if name == "INFO":
            return bulk("# Server\r\nredis_version:7.0.0-double\r\nredis_mode:standalone\r\n")
        if name == "GET":
            entry = _live(keys[0])
            return bulk(entry[0] if entry else None)
        if name in ("SET", "SETEX", "PSETEX"):
            if name == "SET":
                value, options = args[2], [o.decode().upper() for o in args[3:]]
                expires, nx = None, "NX" in options
                for flag, scale in (("EX", 1.0), ("PX", 0.001)):
                    if flag in options:
                        expires = time.time() + float(options[options.index(flag) + 1]) * scale
            else:
                value, nx = args[3], False
                expires = time.time() + float(args[2]) * (1.0 if name == "SETEX" else 0.001)
            if nx and _live(keys[0]):
                return bulk(None)
            DATA[keys[0]] = (value, expires)
            return b"+OK\r\n"
        if name in ("DEL", "EXISTS"):
            count = 0
            for raw in args[1:]:
                if _live(raw.decode()):
                    count += 1
                    if name == "DEL":
                        del DATA[raw.decode()]
            return b":%d\r\n" % count
        if name in ("INCR", "INCRBY"):
            entry = _live(keys[0])
            try:
                count = (int(entry[0]) if entry else 0) + (int(args[2]) if name == "INCRBY" else 1)
            except ValueError:
                return b"-ERR value is not an integer or out of range\r\n"
            DATA[keys[0]] = (str(count).encode(), entry[1] if entry else None)
            return b":%d\r\n" % count
        if name in ("EXPIRE", "PEXPIRE"):
            entry = _live(keys[0])
            if not entry:
                return b":0\r\n"
            DATA[keys[0]] = (entry[0], time.time() + float(args[2]) * (1.0 if name == "EXPIRE" else 0.001))
            return b":1\r\n"
        if name == "TTL":
            entry = _live(keys[0])
            if not entry:
                return b":-2\r\n"
            return b":%d\r\n" % (-1 if entry[1] is None else max(0, round(entry[1] - time.time())))
        if name == "KEYS":
            prefix = keys[0].rstrip("*")
            found = [k for k in list(DATA) if k.startswith(prefix) and _live(k)]
            return b"*%d\r\n" % len(found) + b"".join(bulk(k) for k in found)
    return b"-ERR unknown command '%s'\r\n" % name.encode()


class RedisHandler(socketserver.StreamRequestHandler):
    def handle(self):
        while True:
            line = self.rfile.readline()
            if not line:
                return
            if not line.startswith(b"*"):
                continue
            args = []
            for _ in range(int(line[1:])):
                size = int(self.rfile.readline()[1:])
                args.append(self.rfile.read(size + 2)[:-2])
            try:
                self.wfile.write(execute(args))
            except (IndexError, ValueError):
                self.wfile.write(b"-ERR wrong arguments\r\n")
            self.wfile.flush()


class ThreadingTCPServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


# --- api-key-service ---------------------------------------------------------------------------------------

STAMP = "2025-01-01 00:00:00"
# fields the real service can sort the list by (ApiKey entity properties)
SORTABLE = {"id", "accessKey", "clientId", "status", "createdAt", "updatedAt", "expiredAt", "description"}

KEYS = [
    {"id": 1, "accessKey": "test-access-key-001", "clientId": "client-001", "secret": "AES_ENCRYPTED_SECRET_KEY_001",
     "description": "dev key", "status": "ACTIVE", "allowedIps": "127.0.0.1,192.168.1.0/24", "rateLimitTier": "BASIC"},
    {"id": 2, "accessKey": "test-access-key-002", "clientId": "client-002", "secret": "AES_ENCRYPTED_SECRET_KEY_002",
     "description": "premium key", "status": "ACTIVE", "allowedIps": "*", "rateLimitTier": "PREMIUM"},
    {"id": 3, "accessKey": "expired-access-key", "clientId": "client-003", "secret": "AES_ENCRYPTED_SECRET_KEY_EXPIRED",
     "description": "expired key", "status": "ACTIVE", "allowedIps": "192.168.1.100", "rateLimitTier": "STANDARD", "expired": True},
    {"id": 4, "accessKey": "inactive-access-key", "clientId": "client-004", "secret": "AES_ENCRYPTED_SECRET_KEY_INACTIVE",
     "description": "suspended key", "status": "SUSPENDED", "allowedIps": "10.0.0.0/8", "rateLimitTier": "BASIC"},
    {"id": 5, "accessKey": "enterprise-access-key", "clientId": "enterprise-client-001", "secret": "AES_ENCRYPTED_SECRET_KEY_ENTERPRISE",
     "description": "enterprise key", "status": "ACTIVE", "allowedIps": "203.0.113.0/24,198.51.100.0/24", "rateLimitTier": "ENTERPRISE"},
]
CREATED = [0]
EXPIRED = {key["accessKey"] for key in KEYS if key.pop("expired", False)}
for _key in KEYS:
    _key.update(createdAt=STAMP, updatedAt=STAMP)
REQUESTS = []


class ApiKeyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _reply(self, status, payload):
        raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def _body(self):
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            data = b""
            while True:
                size = int(self.rfile.readline().strip() or b"0", 16)
                if size == 0:
                    self.rfile.readline()
                    return data.decode("utf-8", "replace")
                data += self.rfile.read(size)
                self.rfile.readline()
        return self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode("utf-8", "replace")

    def _handle(self):
        path, _, query = self.path.partition("?")
        path = unquote(path)
        body = self._body()
        if path == "/__admin/requests":
            if self.command == "DELETE":
                REQUESTS.clear()
            return self._reply(200, {"requests": REQUESTS})
        REQUESTS.append({"method": self.command, "path": path, "query": query, "body": body,
                         "headers": {k.lower(): v for k, v in self.headers.items()}})
        del REQUESTS[:-200]
        if path == "/actuator/health":
            return self._reply(200, {"status": "UP"})

        base = "/api/v1/api-keys"
        hidden = lambda key: dict(key, secret="***HIDDEN***")
        if path == base and self.command == "GET":
            sort = urllib.parse.parse_qs(query).get("sort", [])
            if any(s.split(",")[0] not in SORTABLE for s in sort):
                return self._reply(400, {"errorMessage": "Invalid request parameter"})
            page = {"content": [hidden(k) for k in KEYS], "page": 0, "size": 20, "totalElements": len(KEYS), "totalPages": 1}
            return self._reply(200, {"data": page})
        if path == base and self.command == "POST":
            try:
                request = json.loads(body)
                client_id = request["clientId"]
            except (ValueError, KeyError, TypeError):
                return self._reply(400, {"errorMessage": "clientId: must not be blank"})
            CREATED[0] += 1
            created = {"id": 1000 + CREATED[0], "accessKey": f"ak-double-{os.getpid()}-{CREATED[0]}", "clientId": client_id,
                       "secret": f"generated-secret-{CREATED[0]}", "description": request.get("description"), "status": "ACTIVE",
                       "allowedIps": None, "rateLimitTier": request.get("rateLimitTier") or "BASIC",
                       "createdAt": STAMP, "updatedAt": STAMP}
            KEYS.append(created)  # like the real service, a created key can be used right away
            return self._reply(200, {"data": created})
        if path.startswith(base + "/access/") and self.command == "GET":
            key = next((k for k in KEYS if k["accessKey"] == path[len(base + "/access/"):]), None)
            if key is None:
                return self._reply(400, {"errorMessage": "API key not found"})
            if key["status"] != "ACTIVE":
                return self._reply(400, {"errorMessage": "API key is not active"})
            if key["accessKey"] in EXPIRED:
                return self._reply(400, {"errorMessage": "API key has expired"})
            return self._reply(200, {"data": key})
        if path.startswith(base + "/") and self.command == "GET" and path[len(base) + 1:].isdigit():
            key = next((k for k in KEYS if k["id"] == int(path[len(base) + 1:])), None)
            if key is None:
                return self._reply(400, {"errorMessage": "API key not found"})
            return self._reply(200, {"data": hidden(key)})
        return self._reply(404, {"timestamp": STAMP, "status": 404, "error": "Not Found", "path": path})

    do_GET = do_POST = do_PUT = do_DELETE = _handle


def main():
    kind, port = sys.argv[1], int(sys.argv[2])
    if kind == "redis":
        server = ThreadingTCPServer(("127.0.0.1", port), RedisHandler)
    elif kind == "api-key-service":
        server = ThreadingHTTPServer(("127.0.0.1", port), ApiKeyHandler)
    else:
        raise SystemExit(__doc__)
    print(f"{kind} double listening on 127.0.0.1:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
