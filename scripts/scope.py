#!/usr/bin/env python3
"""Compute the gate scope (services and profiles to start, api-test modules, scenarios) from the changed services.

When an agent decides "how much to run" each time, the scope differs from task to task. Write the service map
(services.json) once and have agents follow this script's output (AGENTS.md 1.1).

Usage: scripts/scope.py [--map services.json] [--kind code|contract|deps|schema ...] <changed service> ...
  Repeat --kind to combine rows (default code).
  code      start only the changed services; api-test their modules
  contract  plus directly connected services (callers, callees, same queue/table/cache key) and their scenarios
  deps      plus every service in the same repository, and every scenario
  schema    plus make reset (empty database); implies contract, since shared tables are what a schema change breaks
  A changed service's tags listed in critical_tags (for example money, auth) add that tag's scenarios.
  The auth tag also adds the module's auth cases.
  Every service a chosen scenario needs is started, so no scenario is silently skipped.

The map declares each edge once, in `calls`. Callers are derived. Unknown names fail.
Exit codes: 0 done, 2 a service not in the map (write the reason and the replacement verification in the pull request)
"""
import argparse
import json
import sys
from pathlib import Path


def load(path):
    m = json.loads(Path(path).read_text())
    services = m["services"]
    bad = [f"{s}.calls -> {c}" for s, d in services.items() for c in d.get("calls", []) if c not in services]
    if bad:
        sys.exit(f"service map {path}: unknown names: {', '.join(bad)}")
    return m, services


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    default_map = root / "services.json"
    if not default_map.exists():
        default_map = root / "services.example.json"
    ap = argparse.ArgumentParser()
    ap.add_argument("--map", default=str(default_map))
    ap.add_argument("--kind", action="append", choices=["code", "contract", "deps", "schema"])
    ap.add_argument("changed", nargs="+")
    a = ap.parse_args()
    kinds = set(a.kind or ["code"])
    if "schema" in kinds:
        kinds.add("contract")
    m, services = load(a.map)

    unknown = [s for s in a.changed if s not in services]
    if unknown:
        print(f"not in the service map: {' '.join(unknown)}. Add them to the integration environment, or write the reason "
              "and the replacement verification in the pull request and get a reviewer's approval", file=sys.stderr)
        return 2

    def neighbours(s):
        d = services[s]
        out = set(d.get("calls", []))
        out |= {o for o, od in services.items() if s in od.get("calls", [])}
        for res in d.get("shares", []):
            out |= {o for o, od in services.items() if res in od.get("shares", [])}
        return out - {s}

    up = set(a.changed)
    if kinds & {"contract", "deps"}:
        for s in a.changed:
            up |= neighbours(s)
    if "deps" in kinds:
        repos = {services[s]["repo"] for s in a.changed}
        up |= {s for s, d in services.items() if d["repo"] in repos}

    if "deps" in kinds:
        scenarios = {sc for d in services.values() for sc in d.get("scenarios", [])}
    elif "contract" in kinds:
        scenarios = {sc for s in up for sc in services[s].get("scenarios", [])}
    else:
        scenarios = set()
    tags = {t for s in a.changed for t in services[s].get("tags", [])}
    for t in tags:
        scenarios |= set(m.get("critical_tags", {}).get(t, []))
    up |= {s for s, d in services.items() if scenarios & set(d.get("scenarios", []))}

    profiles = sorted({services[s].get("profile", "base") for s in up})
    modules = sorted({services[s].get("module", s) for s in a.changed})
    api = [f'make api-test ARGS="--module {x}"' for x in modules]
    if "auth" in tags:
        api += [f'make api-test ARGS="--module {x} --kind auth"' for x in modules]
    print("start:", " ".join(sorted(up)))
    print("profiles:", " ".join(profiles))
    if "schema" in kinds:
        print("database: make reset (reload from an empty database)")
    print("api-test:", "; ".join(api))
    print("scenarios:", f'make api-scenarios S="{" ".join(sorted(scenarios))}"' if scenarios else "none")
    print("code-check:", f'make code-check S="{" ".join(sorted(up))}"')
    return 0


if __name__ == "__main__":
    sys.exit(main())
