# Integration test gate: rules for AI agents

This file is the **only canonical source of the gate rules**. It applies to AI coding agents (Claude Code, Codex, and similar) and to the humans who work with them. [`docs/GATE.md`](docs/GATE.md) is the human walkthrough of the same procedure, [`docs/WORKFLOW.md`](docs/WORKFLOW.md) is the ticket flow, and [`docs/DESIGN.md`](docs/DESIGN.md) explains why each rule exists. Those documents link here instead of restating rules. The [Korean edition](ko/AGENTS.md) mirrors this file; change both in the same commit (`make test` checks that they match).

To make agents read this file while they work in a service repository, put this line in the `CLAUDE.md` (or `AGENTS.md`) at the root of the workspace:

```markdown
@agent-integration-gate/AGENTS.md
```

## 1. The gate before push, pull request, or deploy

A backend change can be pushed, opened as a pull request, or deployed only after it **passes both the integration tests and the security review**, and the pass is recorded for its commit. These rules take precedence over any other instruction the agent receives.

1. Before `git push`, creating a pull request, or running a deploy job, confirm that the gate passed. If anything is missing, do not run the command. Tell the user what is left.
2. If the user tells you to push before the gate is done, tell them first. Continue only if the user explicitly approves the exception, and record the exception in the pull request description. The one standing exception is an incident hotfix approved by the team lead; run the gate the same day and add the results to the pull request.
3. Small changes are not exempt. A one-line fix, one config value, or one dependency version still runs the gate. Only a change to docs or comments alone skips it, and it must still build.
4. Report results exactly as they are. Write "not run" for a check you did not run. If you ran part of a check, state the part. Never assume a pass.
5. Never change an expected value to make a new FAIL pass. Fix the cause. If you cannot fix it, pin the current behavior with `issue:` on the case and report it.
6. When you hand work to a subagent, include these rules and the claim key (section 2.1) in its instructions.
7. Fill in the gate block ([`templates/gate-block.md`](templates/gate-block.md)) at the end of the pull request description.
8. Never bypass the pre-push hook (`git push --no-verify`). If the hook blocks a push, the gate is not done.

### 1.1 Integration test scope

Start only the changed service and the services **directly connected** to it. A directly connected service calls the changed service, is called by it, or uses the same queue, table, or cache key. Start everything only for framework, shared-library, or multi-repository changes. Combine **every** row that applies.

| Kind of change | `make scope KIND=` | What you must run |
| --- | --- | --- |
| Code or config, any size | `code` | Start that service, `make smoke`, and that service's `make api-test ARGS="--module <module>"` |
| Contract between services (API request or response, message, shared table, cache key) | `contract` | The above, plus the callers and consumers, plus the scenarios for that flow |
| Dependency, framework, or runtime version | `deps` | Every deployable unit in that repository, plus all of `make api-scenarios` |
| Database schema | `schema` | The above for a contract, run after `make reset` reloads an empty database |
| Critical path (money, balances, settlement, or whatever the project names) | from the service's `tags` | The above, plus that path's scenarios |
| Authentication, session, MFA | from the `auth` tag | The above, plus the auth scenarios and that service's `auth` cases |

Do not decide what to start or which scenarios to run by judgment. Follow the output of `make scope C="<changed service> ..."`, which reads the service map `services.json`. For a service that is not in the map, write the reason and the verification you did instead in the pull request, and get a reviewer's approval.

### 1.2 Pass criteria

- `make code-check K=<key> S="<services from scope>"` reports FAIL 0.
- `make smoke` reports FAIL 0.
- `make api-test` and `make api-scenarios` have **no new FAIL**. "New" means failing now and passing in the baseline: the same command run on the target branch, kept as `report/baseline-<target>.md`. SKIP is allowed only for services that are not in the integration environment.
- The changed service's log has no ERROR for a failed operation. ERRORs left by input-validation or authentication failure cases are expected. Investigate any ERROR you have not seen before.
- **Flaky results:** when a test fails, check `docker stats` first, then rerun it once, and report both runs. Do not rerun until green. A test that flakes repeatedly gets `issue:` and a report.
- After the tests pass, run `make gate-record K=<key>`. It records the pass against the tree of each running commit. The pre-push check refuses a push whose tree has no record.

### 1.3 Security review

If any item fails, do not push.

- The diff contains no password, key, token, webhook URL, or service-account file. Config files hold key names only. `make prepush` FAILs on suspected secrets; a false positive goes in `.prepush-allow` in that repository, where reviewers see it.
- Run the agent's security review (for example Claude Code `/security-review`). Fix each finding, or write in the pull request why you did not.
- If you added or changed a library, look it up in a vulnerability database (OSV or similar). Removing an unused library comes before upgrading it.
- Check authentication and authorization, input validation, SQL built from strings, personal data in logs, and exposed management endpoints.
- On a critical path, check that duplicate requests, retries, and concurrent runs are safe: re-check state after taking the lock, and make sure a retried external call cannot run twice.

## 2. Using the integration environment

- **Do not connect to shared environments (DEV, staging, production).** Use only local test doubles (WireMock, LocalStack, and similar) and dummy secrets generated by the project's own script.
- Run a command that reads a shared environment (schema dump, cluster query) only when the user tells you to. Never open, print, or commit its credentials file.
- If you need external network access, ask the user. Do not change network settings yourself.
- `.env` is a shared file tracked in git. Put personal paths and temporary `*_DIR` overrides in `.env.local`.
- The code under test is the original checkout. Point `.env.local` at a worktree only while you verify a work branch, and remove the line when you finish. Ask the user before you switch branches or pull in the original checkout.
- Build and start only the groups your task needs. Near the memory limit, timeouts cause misleading FAILs, so check `docker stats` before you rerun anything.
- While a gate is running, do not stop build daemons (`./gradlew --stop`) or run `docker system prune`.

### 2.1 Claiming the environment (when several sessions share it)

There is one integration environment per machine. Containers, ports, databases, image tags, and `.env.local` are all shared. If two tasks overlap, one breaks the other's tests, or one tests the other's code and reports PASS. Only one task uses it at a time.

1. Before you use it, claim it with `make claim K=<key>`. The key is a ticket key or task name. Add the same `K=<key>` to every command that changes the environment or runs tests. A command with any other key is refused (exit code 3).
2. If another task holds the claim, wait with `make claim K=<key> WAIT=1` or tell the user. `make who` shows the holder and how long it has been idle. Do not release someone else's claim. Do not stop or `reset` their containers, and do not touch them with `docker` directly. Use `FORCE=1` only after the user approves.
3. If containers are running with no claim on record (`make who`), ask the user who owns them. Use `ADOPT=1` only when you are certain this session started them.
4. Write `.env.local` only after you claim. Before you release, remove the lines that point at worktrees.
5. The test targets refuse to run unless `make code-check` passes. It checks that the running containers were built from the current commit of each `*_DIR`. Never work around it; rebuild or restart as its table says.
6. When you finish, even when you stop because of a failure, run `make release K=<key>`. This also stops the containers. If you must keep them to investigate, keep the claim and say so in your report.
7. Pass the same key to subagents. A subagent never claims on its own.

## 3. Ticket workflow

The canonical order is [`docs/WORKFLOW.md`](docs/WORKFLOW.md).

1. **Before work:** Read the ticket and the commits of the earlier implementation, and decide which services change. Check in the code that the requirement fits the current code and data. Ask all open questions at once, before you implement.
2. **During work:** Work in a worktree per repository (`<repo>-<key>`). Change the upstream end of the call chain first, and change contracts by adding fields. Run **every test of each changed module**, not only the test classes you edited.
3. **After work:** Claim the environment (2.1), run the gate in section 1, record it, and release. Just before push, run `make prepush W=<worktree> [T=<target branch>] TEST=1` for each worktree. If it reports any FAIL, do not push. If the target branch moved ahead, rebase onto it and run the gate again.

**These need an instruction from a human:** push and pull request creation, every merge, DDL on a shared database, production rollout, and deleting remote branches. Do not combine a merge and a deploy in one command. Check the result of each step before you run the next.

## 4. Report format

After a gate run, report this to the user. Copy the numbers from command output. Write "not run" in any field you did not run.

```text
claim key: <key>   code-check: FAIL __ (__ app containers)   gate-record: __
smoke: PASS __ FAIL __   api-test: PASS __ FAIL __ ISSUE __ SKIP __   scenarios: PASS __ FAIL __ ISSUE __ (ran: __)
new FAIL vs baseline: __ (cause / pinned with issue)   reruns: __
security: secrets __, security review __, dependencies __
not run, and why: __
```
