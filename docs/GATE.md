# Running the gate

A walkthrough of the gate for humans. The rules themselves (scope, pass criteria, security review, exceptions) are in [`AGENTS.md`](../AGENTS.md), the only canonical source. This page only shows how to run them.

## 1. Decide the scope

```bash
make scope C="ledger" KIND="contract schema"
```

It prints the services and profiles to start, the api-test modules, the scenarios, and the `make code-check S=...` line to use. The kinds and what each one adds are in `AGENTS.md` 1.1.

## 2. Run

```bash
make claim K=<key>                          # claim; add K=<key> to every command below
echo 'MONEY_DIR=../money-<key>' >> .env.local   # only when verifying a worktree, and only after claiming
make build K=<key>                          # each app image goes through scripts/build-image.sh
make reset K=<key>                          # when the schema changed; otherwise make up
make code-check K=<key> S="<services>"      # are the running containers the current commits?
make smoke K=<key>                          # each test target runs code-check first and refuses on FAIL
make api-test K=<key> ARGS="--module <module>"
make api-scenarios K=<key> S="<scenarios>"
make gate-record K=<key>                    # records the pass for each running commit's tree
make release K=<key>                        # release and stop the containers; it reminds you of leftover *_DIR lines
```

Then, for each worktree:

```bash
make prepush W=../money-<key> T=develop TEST=1
```

## 3. Read the results

- The pass criteria are in `AGENTS.md` 1.2. A new FAIL is one that passes in the baseline, `report/baseline-<target>.md`. Make the baseline by running the same commands on the target branch.
- If something fails, fix the cause and run again. If you cannot fix it, pin it with `issue:` (`docs/TEST-MODEL.md` section 3), add it to the pull request, and tell the owner.
- If `make prepush` reports `no gate record`, the commit you are pushing is not the one the gate ran on. Run the gate again on this commit.

## 4. Install the pre-push hook once

```bash
make install-hook W=../money          # once per repository; covers every worktree
git -C ../money config gate.target develop
```

After that, `git push` runs the pre-push check, so a push without a gate record fails for agents and humans alike.

## 5. Pull request block

Paste [`templates/gate-block.md`](../templates/gate-block.md) at the end of the pull request description. Reviewers do not approve a block with empty fields.
