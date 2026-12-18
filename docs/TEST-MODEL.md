# Test model: cases and scenarios

The gate runs three layers of tests. Each project writes its own runners, but if they follow this model, an agent reads and reports the results the same way everywhere.

| Layer | Command | What it checks | Output |
| --- | --- | --- | --- |
| smoke | `make smoke` | Startup, health, connections (database, queue, cache), runtime settings, ERROR logs | PASS / FAIL / KNOWN |
| cases | `make api-test` | One API: request to response, plus database, cache, and queue effects for writes | `report/latest.md` |
| scenarios | `make api-scenarios` | A flow across several services, to the end | `report/scenarios.md` |

## 1. Extract the API inventory from code

Before writing cases, extract the API list from the repository code (controller annotations, gateway routes, and so on) into `catalog/inventory.tsv`. Never edit it by hand. The runner compares the inventory with the cases and reports **APIs with no case** and **cases for APIs that no longer exist** (with `--strict`, either one fails the run). This catches an agent that adds an API and forgets its cases.

## 2. Cases

One file per module, `cases/<module>.yaml`. Example: [`examples/cases/example-service.yaml`](../examples/cases/example-service.yaml)

| `kind` | Meaning | Example |
| --- | --- | --- |
| `success` | Expected to succeed | Valid auth and parameters: 200 / code 0 |
| `auth` | Expected to fail authentication | No token, expired or forged token, another member's resource |
| `input` | Expected to fail validation | Missing required field, wrong format or range |
| `state` | Expected to fail on state | Insufficient balance, unverified member, already processed |
| `notfound` | Missing resource | Unknown id |

- Each expectation states **both the HTTP status and the application error code**. Many APIs return 200 with an error code in the body.
- `auth` cases are generated from each module's authentication rules (public, logged in, internal, signed). The report lists APIs that are open without authentication.
- Write APIs are checked beyond the response: database rows, cache keys, and queue messages.
- For calls to external vendors, check **that the test double actually received the request**, as `expect.wiremock` does. A 200 response does not prove that a non-empty body went out.
- Values that change on every run, such as `{{run}}`, keep write APIs from colliding with earlier runs.

## 3. `issue:` pins a known problem to its current behavior

A FAIL you cannot fix (another team's code, out of scope) is not "corrected" to the right value, and the case is not deleted. Set the expectation to **what the system does now**, and describe the problem in `issue:`.

```yaml
- endpoint: POST /api/v1/orders
  kind: input
  name: empty body
  expect: {http: 500}
  issue: "No validation, database error 500. Should be 400"
```

- The report counts these separately from PASS, so they form the list of known problems.
- When someone fixes the bug, the result no longer matches and the case FAILs. Confirm the fix, delete `issue:`, and set the correct expectation.
- When an agent pins a new FAIL with `issue:`, it must report it (the "pinned with issue" field of the gate block).

## 4. Scenarios

Files named `scenarios/NN_<name>.py` run in name order. Example: [`examples/scenarios/30_deposit.py`](../examples/scenarios/30_deposit.py)

```python
TITLE = "Deposit: issue address, external webhook, ledger update"
NEEDS = ["money"]          # required profiles; SKIP if they are not running

def run(sc):
    ...
```

| Helper | Meaning | On mismatch |
| --- | --- | --- |
| `sc.check(name, actual, expected)` | Equality | Stops the scenario (later steps depend on earlier results) |
| `sc.ok(name, condition)` | Condition | Stops |
| `sc.issue(name, actual, current, description)` | Pins a known problem's current behavior | FAILs once the problem is fixed |
| `sc.note(description)` | Records a step replaced by synthetic data | — |

Rules for writing scenarios:

- **The scenario creates its own members and data.** It signs up a new member on every run and never touches the shared test members. Steps that need a real device or a vendor crypto module (identity verification, for example) are replaced by a synthetic flag in the database and recorded with `sc.note`.
- **Go to the end of the flow.** Do not stop at the API response. Check database state, queue messages, cache keys, requests sent to external test doubles, and notifications.
- **Send the same input twice.** On critical paths, check that a resent webhook or a retry creates no duplicate.
- **Peek at queues, do not consume.** Fetch through the management API and requeue, or bind a separate observer queue to the exchange and read the copy. This works even while the consumer service is running.
- **Run scheduled jobs by hand.** Call the handler directly instead of waiting for the schedule.
- **If you changed behavior on purpose, update the scenario to check the new behavior. Do not loosen it.** For example, after adding log masking, check that the raw value is absent and the masked form is present.
- Scenarios leave data behind. When you need a clean verdict, run them after `make reset`.

### 4.1 Baseline and flaky results

- A FAIL is "new" only against a baseline: the same command run on the target branch, kept as `report/baseline-<target>.md`. Have the runner write a comparable report (one line per case or step with its result) so the comparison is a diff, not a judgment.
- Flaky results follow `AGENTS.md` 1.2: one rerun after checking memory, both runs reported, repeated flakes pinned with `issue:`.

## 5. Test doubles

| Target | Double | What to check |
| --- | --- | --- |
| External HTTP vendors | WireMock mappings, plus a catch-all 404 | The request log (`/__admin/requests`): bodies and headers sent |
| Cloud key management and storage | LocalStack | Fixed key material, so ciphertext is the same after a restart |
| Webhook signatures | Sign with a test key | Valid signature, wrong key, tampered body |
| External DNS | Block external names on the container network | An unmapped call fails at once with `UnknownHost` |
