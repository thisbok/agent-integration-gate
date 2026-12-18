# Design: the failures to prevent when AI agents run integration tests

Every rule and script in this repository exists to prevent **one concrete failure**. F1 to F12 happened in practice; F13 and F14 were found in review. Before you remove or change a rule, check that the failure it prevented is still prevented somewhere else.

## 0. Assumptions

- A dozen or so microservices, connected by HTTP, message queues, shared tables, and cache keys.
- Humans and AI agents share **one local integration environment** (docker compose) on one machine. Several agent sessions run at the same time.
- Nothing connects to external vendors (payments, SMS, identity checks, cloud key management) or to shared environments (DEV, production).

## 1. Why unit tests are not enough

During a large framework and runtime upgrade, every regression we found **passed compilation and unit tests. Each one showed up only when the services ran and received real calls or messages.**

| Regression | Symptom | How it surfaced |
| --- | --- | --- |
| A message listener was not registered | Messages were silently not processed | The queue length never dropped |
| A websocket endpoint | Handshake returned 500 | A real connection |
| HTTP client converter order | Outbound message bodies were empty | The send step of a scenario, and the request log of the vendor test double |
| Livelock in a job processor | A state never finished | A scenario that runs to the end |

The last one came from a **small fix** for a different bug. That is why the rules say that small changes are not exempt.

## 2. Failures specific to agents, and the countermeasures

| # | Failure | Countermeasure | Where |
| --- | --- | --- | --- |
| F1 | **Reports a pass it assumed.** Runs part of the suite and writes "passed", or leaves out scenarios it did not run | A fixed report format. Every field not run says "not run". Numbers are copied from command output | `AGENTS.md` section 4, `templates/gate-block.md` |
| F2 | **Makes a FAIL go away by editing the expected value.** "Fixes" the test until it is green | Editing expected values is forbidden. If the agent cannot fix the cause, it **pins the current behavior** with `issue:`, which turns into a FAIL when someone fixes the bug later | `docs/TEST-MODEL.md` section 3 |
| F3 | **Verifies someone else's code and reports PASS.** Tests against an image another session built, an old commit, an image with uncommitted changes, or a stale gitignored build artifact | Images are built from `git archive HEAD` by default, so only committed content can enter, and carry provenance labels (repository, commit). The test targets refuse to run until the running containers match the repositories as they are now | `scripts/build-image.sh`, `scripts/code-check.sh`, `Makefile` |
| F4 | **Two sessions use the environment at once.** One session's `reset` cuts off the other's tests | A claim (lease), taken atomically with a directory rename, with a heartbeat that shows how long the holder has been idle. Every command that changes the environment checks the key. Other sessions' claims and containers are never touched; the agent asks a human | `scripts/claim.sh`, `require_claim` in `lib.sh` |
| F5 | **Picks a different scope each time.** Starts everything one day and only the changed service the next | Write the service map once and compute scope from it | `services.json`, `scripts/scope.py` |
| F6 | **Skips the gate "because the change is small"** | The only exemption is docs or comments alone | `AGENTS.md` section 1, rule 3 |
| F7 | **Pushes as soon as the user says push** | The rules state that they take precedence over other instructions. An exception needs explicit approval and a note in the pull request | `AGENTS.md` section 1, rule 2 |
| F8 | **A subagent does not know the rules** | Hand-offs include the rules and the claim key. Subagents never claim on their own | `AGENTS.md` section 1 rule 6, section 2.1 rule 7 |
| F9 | **Connects to a shared environment or real secrets** | Only local test doubles and dummy secrets. Commands that read a shared environment run only when the user says so | `AGENTS.md` section 2 |
| F10 | **The situation changes between the gate and the push.** The target branch moved ahead, or migration numbers now collide | A separate pre-push check. It does not replace the gate. It only checks that the gate result is still valid | `scripts/prepush-check.sh` |
| F11 | **Runs only the test classes it edited** | Run every test of each changed module. Contract tests that compare against golden files only fail when the whole module runs | `make prepush TEST=1` |
| F12 | **Bundles steps that need human approval into one command** (merge and deploy together) | A list of approval points. Each step's result is checked before the next command runs | `docs/WORKFLOW.md` |
| F13 | **Runs the gate, commits again, and pushes.** The pushed commit is not the one that was tested | `make gate-record` stores the pass under the commit's tree hash. A git pre-push hook runs the pre-push check, which refuses a tree with no record. The rule is enforced by git, not only by prose | `scripts/gate-record.sh`, `scripts/install-hook.sh` |
| F14 | **Reruns a failing test until it is green** | One rerun after checking memory, both runs reported, repeated flakes pinned with `issue:`. "New FAIL" is defined against a recorded baseline, not against memory | `AGENTS.md` 1.2 |

## 3. Principles

1. **One canonical source for the rules.** `AGENTS.md` holds every rule. The other documents explain or walk through it and link to it instead of restating it, because two copies of a rule drift. A wiki copy is only a copy. The Korean edition mirrors the English one, and `make test` checks their structure.
2. **Import, do not copy.** Service repositories pull in the rules with one line in the workspace `CLAUDE.md` (`@agent-integration-gate/AGENTS.md`). When the rules change, `git pull` brings the change.
3. **Commands instead of judgment, and structure instead of prose.** Wherever an agent would have to judge (scope, provenance, claims), a script answers. Wherever a rule can be enforced (code-check before tests, gate record before push), a script or hook enforces it. Prose rules cover only what neither can catch.
4. **Never print values.** The secret check prints file and line only. Agent transcripts are seen by more people than you expect.
5. **Start only what is connected.** Starting everything hits the memory limit, timeouts produce misleading FAILs, and the cause of a failure is harder to find. Start everything only for framework, shared-library, or multi-repository changes.
6. **Run without external network access.** Fetch dependencies and images once (offline cache) and build with offline flags after that. If something is missing, the agent reports it instead of working around it (another version, skipped tests).
7. **Synthetic data, test doubles, and recorded requests.** External vendors are replaced by test doubles such as WireMock, and the double's request log shows exactly what was sent out. Steps that need a real device or a vendor's crypto module are replaced by synthetic flags in the database, and the scenario records that it did so (`sc.note`).

## 4. What we chose not to do

- **One environment per session.** This is the cleanest option, but a laptop has memory for only one. With enough memory, a compose project per key is better than a claim (`IT_PROJECT=it-<key>`, with ports split as well).
- **Letting the agent narrow the scope.** Sessions chose different scopes for the same change, so scope is now computed from the service map.
- **Turning FAILs into SKIPs.** SKIP is only for services that are not yet in the integration environment.
