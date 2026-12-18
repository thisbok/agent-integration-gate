"""Example scenario (docs/TEST-MODEL.md section 4). Service, table, and queue names are examples.
The `sc` helpers come from the project's scenario runner."""

TITLE = "Deposit: issue address, external webhook, ledger update, notification, no duplicate on resend"
NEEDS = ["money"]


def run(sc):
    m = sc.new_member("scn-deposit")                     # a new member on every run
    sc.note("Identity verification needs a real device; replaced by a synthetic flag in the database")
    sc.sql("UPDATE user SET kyc_done = 1 WHERE id = %s", m.uid)

    r = sc.api(m, "POST", "/api/v1/deposit-addresses", {"asset": "ETH"})
    sc.check("issue address code", r["code"], 0)
    addr = r["data"]["address"]
    sc.ok("custody double received a vault create request", sc.wm_find(r"^/custody/vaults$", method="POST"))

    tx = f"0x{sc.run_id}"
    sc.webhook("custody", {"txHash": tx, "to": addr, "amount": "0.05", "status": "COMPLETED"})
    sc.job("depositWebhookHandler")                      # run the scheduled job by hand
    row = sc.one("SELECT status, amount FROM deposits WHERE tx_hash = %s", tx)
    sc.check("deposit status", row["status"], "DONE")
    sc.check("ledger balance", sc.balance(m, "ETH"), "0.05")
    sc.ok("deposit event published", sc.mq_peek("ledger.deposit", contains=tx))
    sc.ok("notification sent", sc.notifications("DEPOSIT_DONE", m.uid))

    sc.webhook("custody", {"txHash": tx, "to": addr, "amount": "0.05", "status": "COMPLETED"})
    sc.job("depositWebhookHandler")
    sc.check("deposit rows after resend", sc.one("SELECT COUNT(*) n FROM deposits WHERE tx_hash = %s", tx)["n"], 1)
    sc.check("balance after resend", sc.balance(m, "ETH"), "0.05")

    sc.issue("address for unknown asset", sc.api(m, "POST", "/api/v1/deposit-addresses", {"asset": "NOPE"})["code"], 0,
             "Swallows the exception and reports success. Should return an error code")
