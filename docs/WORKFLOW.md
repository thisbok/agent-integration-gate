# Ticket workflow: where the agent stops and a human decides

The order of work from taking a ticket to shipping it. The agent summary is section 3 of [`AGENTS.md`](../AGENTS.md). If you change the order here, change that section in the same commit.

## Overview

| Stage | Who | What happens | Done when |
| --- | --- | --- | --- |
| 1. Before work | Agent, then human | Read the ticket and the earlier implementation. Ask open questions **all at once** | Requirements and scope are written down |
| 2. During work | Agent | Implement in a worktree, run every test of each changed module | Module tests pass, local commit |
| 3. After work | Agent | Claim, run the gate, record it, release, run the pre-push check | No new FAIL, gate recorded, gate block written |
| 4. Push and pull request | **Human instruction** | Push, open the pull request | The pull request has the gate block |
| 5. Merge and deploy | **Human instruction** | Merge, DDL on shared environments, deploy | Each result checked before the next step |
| 6. Clean up | Agent | Remove worktrees and local branches | Only the original checkouts remain |

**Points that need an instruction from a human.** The agent stops here and asks.

- Push and pull request creation
- Every merge
- DDL on a shared (DEV or production) database. The agent hands over the SQL and waits to hear that it ran
- Production rollout
- Deleting remote branches

Never combine a merge and a deploy in one command.

## 1. Before work

1. Read the ticket and any linked tickets. Find the earlier implementation with `git log --grep`, and decide **which services and repositories change**.
2. Follow the code to check that the requirement fits the current code and data. The same word can mean different values on screen, in the database, and in an external system.
3. Check whether the change reverses behavior an earlier design chose on purpose, and whether existing data must be recalculated.
4. Ask all open questions at once, before you implement, and write the decisions down.

## 2. During work

1. Create a worktree per repository. Do not touch the original checkout, because the integration environment points at it.

   ```bash
   git -C ../<repo> worktree add -b <type>/<ticket>-<summary> ../<repo>-<key> origin/develop
   ```

   Work that spans several repositories uses the same branch name and the same key in each. Use the claim key as the worktree key.
2. Change the **upstream end** of the call chain first: the service that produces a value, then the one that stores it, then the one that computes or displays it.
3. Change contracts between services **by adding fields**, and decide what the receiver does when the field is absent. This keeps things working when deploys happen out of order.
4. Record database changes as migration files. Where you can, add columns with defaults so the migration can run while the old version is still serving.
5. Run **every test of each changed module**. If you changed an existing expected value, write down why (requirement change, new contract field).
6. Commit locally only.

## 3. After work

Follow [`GATE.md`](GATE.md) exactly.

1. Decide the scope with `make scope C="<changed service>" KIND="..."`.
2. `make claim K=<key>`, point `.env.local` at the worktree, then build, (reset), **code-check**, smoke, api-test, api-scenarios, and `make gate-record`.
3. Check that the new value actually flows through. If no case covers it, insert a row in the local database, call the API, and delete the row afterwards.
4. Security review.
5. Remove the worktree lines from `.env.local` and run `make release K=<key>`.
6. For each worktree, run `make prepush W=../<repo>-<key> TEST=1`. If the target branch moved ahead, rebase onto it and **run the gate again**.
7. Report in the format of `AGENTS.md` section 4, and wait for the instruction to push.

## 4. Clean up (stage 6)

Remove only worktrees that are **clean and pushed**. Do not touch other tasks' worktrees or remote branches.
