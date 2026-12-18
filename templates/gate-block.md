## Verification gate
- Changed services:
- Also verified: (output of make scope)
- Integration tests: code-check FAIL __ / smoke PASS __ / api-test PASS __ ISSUE __ SKIP __ / scenarios PASS __ ISSUE __ (ran: __)
- New FAIL vs baseline: __, newly pinned with issue: __, reruns: __
- Gate record: tree __
- Security review: secrets __, security review __, dependencies __
- Skipped, and why:
- Approved exceptions:

<!-- Filled-in example
## Verification gate
- Changed services: ledger
- Also verified: payment-adapter, web-api, notify-worker, auth-service (calls, shared queue, login scenario)
- Integration tests: code-check FAIL 0 / smoke PASS 180 / api-test PASS 791 ISSUE 12 SKIP 10 / scenarios PASS 4 ISSUE 1 (ran: deposit login mq_consumers withdraw)
- New FAIL vs baseline: 0, newly pinned with issue: none, reruns: none
- Gate record: tree 3f2a9c1d0
- Security review: secrets none, security review 0 findings, no dependency changes
- Skipped, and why: none
- Approved exceptions: none
-->
