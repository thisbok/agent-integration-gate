# agent-integration-gate

Rules and tools that make AI coding agents (Claude Code, Codex, and similar) **verify backend changes in a local integration environment and push only what passed**. This is a model repository: adapt it to your own services. Korean edition: [한국어](ko/README.md).

Tell an agent that changes a dozen microservices "run the tests, then push" and this happens:

- It runs part of the suite and reports "passed".
- It edits the expected value of a failing test until it is green.
- It tests an image another session built and says your change passed.
- Two sessions use the same environment at once and cut off each other's tests.
- It runs the gate, commits one more fix, and pushes the untested commit.
- It skips the integration tests "because it is a one-line change".

This repository prevents each of these with a rule ([`AGENTS.md`](AGENTS.md)) and, wherever possible, with a script or a git hook that enforces the rule instead of trusting the agent to follow it. [`docs/DESIGN.md`](docs/DESIGN.md) maps each failure to its countermeasure.

## Contents

| Path | Content |
| --- | --- |
| [`AGENTS.md`](AGENTS.md) | **The only canonical source of the rules.** Imported with one line from the workspace `CLAUDE.md` |
| [`docs/DESIGN.md`](docs/DESIGN.md) | Failures F1 to F14 and their countermeasures, principles, and what we chose not to do |
| [`docs/GATE.md`](docs/GATE.md) | Walkthrough of running the gate |
| [`docs/WORKFLOW.md`](docs/WORKFLOW.md) | Ticket flow and the points that need a human |
| [`docs/TEST-MODEL.md`](docs/TEST-MODEL.md) | Smoke, cases, and scenarios; pinning with `issue:`; baseline; test doubles |
| [`docs/ADOPTING.md`](docs/ADOPTING.md) | How to adopt this in your project |
| [`docs/PUBLISHING.md`](docs/PUBLISHING.md) | Review before publishing |
| `scripts/claim.sh` | Claim (lease): one task uses the environment at a time; heartbeat shows idle holders |
| `scripts/build-image.sh`, `scripts/code-check.sh` | Images built from committed content with provenance labels; check that running containers are the current commits |
| `scripts/gate-record.sh`, `scripts/install-hook.sh` | Record the gate pass per commit tree; git pre-push hook that refuses an unrecorded tree |
| `scripts/scope.py`, `services.example.json` | Changed services to what to start and which scenarios to run |
| `scripts/prepush-check.sh` | Pre-push check: uncommitted changes, target branch moved, gate record, migration versions, secrets, module tests |
| `scripts/public-scan.sh`, `scripts/i18n-check.py` | Pre-publish scan; structure check between the English and Korean editions |
| `tests/run.sh` | Tests for the scripts, run by `make test` and CI |
| `templates/gate-block.md` | The gate block for pull requests |
| `examples/` | Example case file and scenario |
| `ko/` | Korean edition of every document |

## Quick start

```bash
# in your workspace
git clone <this repository> agent-integration-gate
echo '@agent-integration-gate/AGENTS.md' >> CLAUDE.md      # or @agent-integration-gate/ko/AGENTS.md
cd agent-integration-gate && cp .env.example .env && cp services.example.json services.json
make install-hook W=../money                # once per service repository

make scope C="ledger" KIND=contract         # what to start and run
make claim K=ticket-123                     # claim
make code-check K=ticket-123                # after build and up: are these my commits?
make gate-record K=ticket-123               # after the tests pass
make release K=ticket-123                   # release
make prepush W=../money-ticket-123 TEST=1   # just before push (the hook runs it too)
```

Startup and test commands (`build`, `up`, `smoke`, `api-test`, `api-scenarios`) differ per project. Edit the "project fills in" section of the `Makefile`, in the order given in [`docs/ADOPTING.md`](docs/ADOPTING.md).

## Requirements

bash (3.2 or later), git, docker compose, and python3 (standard library only). macOS or Linux.

## License

MIT. See [`LICENSE`](LICENSE).
