# Adopting this in your project

## 1. Folder layout

```text
<workspace>/
  CLAUDE.md                     <- one line: "@agent-integration-gate/AGENTS.md"
  agent-integration-gate/       <- this repository (or your internal fork of it)
  <service repo A>/             <- original checkout; the integration environment points here
  <service repo A>-<key>/       <- worktree for a ticket
```

Agents read the `CLAUDE.md` (or `AGENTS.md` for Codex and others) in the working folder and its parents. Import the rules instead of copying them, so `git pull` keeps them current.

## 2. What to fill in

| Order | File | Content |
| --- | --- | --- |
| 1 | `.env` (copy `.env.example`) | `IT_PROJECT`, and one `*_DIR` per service repository |
| 2 | `docker-compose.yml` | Middleware (database, queue, cache), test doubles (WireMock, LocalStack), and the apps. App images are `$IT_PROJECT/<app>:local`; groups are compose profiles |
| 3 | `make build` | For each app, run `scripts/build-image.sh <app> $<X>_DIR`. By default the image is built from `git archive HEAD`, so the Dockerfile builds the artifact itself (multi-stage). If your Dockerfile copies an artifact built outside docker, set `IT_BUILD_CONTEXT=worktree` and `IT_ARTIFACT_FRESH=1` right after building it from HEAD |
| 4 | `services.json` (copy `services.example.json`) | For each service: repo, profile, calls (callers are derived), shares, scenarios, tags. **This map is the canonical source of gate scope** |
| 5 | The "project fills in" targets of the `Makefile` | build, up, reset, smoke, api-test, api-scenarios. Start each with `$(CLAIM_CHECK)`. Keep `$(CODE_CHECK)` on smoke, api-test, and api-scenarios: that line is what makes them refuse to test the wrong code |
| 6 | `prepush.d/*.sh` (optional) | Project-specific pre-push checks. Exit 0 for ok, 10 for WARN, anything else for FAIL |
| 7 | Critical paths in `AGENTS.md` 1.1 | The paths your project treats as critical, and their scenarios |
| 8 | Each service repository | `make install-hook W=<repo>` once, and `git config gate.target <branch>` |
| 9 | Runners | Write reports to `report/` (or `IT_REPORT_DIR`), one line per case or step with its result, so `make gate-record` can store them and a baseline comparison is a diff |
| 10 | Secrets | A project script that writes dummy secrets for the test doubles (for example with `openssl rand`). This repository does not ship one |

## 3. Suggested order

1. Start with smoke. Starting the services and checking health and connections already catches many runtime regressions.
2. Extract the API inventory, then generate the `auth` cases. The list of APIs open without authentication is the first payoff.
3. Write one or two scenarios for critical paths (money, login). One flow that runs to the end catches more regressions than hundreds of cases.
4. Add the remaining cases as tickets touch each API.

## 4. Memory budget

A dozen JVMs on one laptop exhaust memory first. In our experience, timeouts start to cause misleading FAILs above about 80% of the limit.

- Measure each profile's memory and write it down (`docker stats`).
- Running JVMs with a small collector (Serial GC), returning unused heap, and `MALLOC_ARENA_MAX=2` cuts memory a lot.
- Do not run heavy tools such as a static analysis server alongside the gate.
- Build caches keep growing. Clean them when no gate is running.

## 5. Offline

While external network access is available, do it all in one pass: check tools, clone repositories, fill the dependency cache (one online build), pull and archive images (`docker save`), generate dummy secrets, and confirm that everything builds and starts. After that, build with `mvn -o` or `./gradlew --offline`. If a missing dependency breaks the build, the agent reports it instead of working around it.

## 6. Make the agent unable to skip the hook

A git hook stops `git push`, but `git push --no-verify` skips it. Deny that in the agent's permissions. For Claude Code, in the workspace `.claude/settings.json`:

```json
{
  "permissions": {
    "deny": ["Bash(git push --no-verify:*)", "Bash(git push * --no-verify*)", "Bash(git -c core.hooksPath*)"]
  }
}
```

## 7. Keep this repository honest

`make test` runs `tests/run.sh`: the scripts against throwaway git repositories (no docker), the structure check between the English and Korean editions, and shellcheck when it is installed. `.github/workflows/ci.yml` runs the same on every push.
