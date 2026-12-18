# Review before publishing

This repository is a **generalized rewrite** of an internal integration environment. It was not made by copying the internal repository and deleting things, so its git history contains nothing internal. To keep it that way, follow the rules below.

## 1. What never goes in

| Kind | Examples | Instead |
| --- | --- | --- |
| Company, product, and domain names | Company name, internal domains | Leave out |
| Service, repository, and module names | Real service names | Example names such as `web-api` or `ledger` |
| External vendors and accounts | Payment, custody, or SMS vendor names, account IDs | "custody test double", "SMS vendor double" |
| Infrastructure | Private IPs, cluster and registry addresses, context names | Leave out |
| Documentation systems | Wiki page numbers or IDs, ticket keys | `<ticket>` |
| People | Names, email addresses, home directory paths | Leave out |
| Measurements that reveal internals | Real table, queue, or error code names, case counts | Example values. Round numbers if scale matters |
| Secrets | Even dummy keys in the real format | Generate at run time with a script |

## 2. Checks

```bash
cp public-denylist.example .public-denylist   # regexes for company, service, vendor, and people names (never committed)
make public-scan                               # denylist, plus home paths, private IPs, emails, secrets, private keys
git log -p | grep -inE -f <(grep -vE '^(#|$)' .public-denylist) | cut -c1-80   # history too (strip comments and blank lines, or every line matches)
```

- `public-scan` prints file and line only, never the matched value.
- Delete each matched line or replace it with an example name. If an example email or IP in the docs matches, use `example.com` or the RFC 5737 documentation ranges.
- Commit author emails are public too. Before pushing to a public remote, check `git log --format='%an <%ae>' | sort -u`.

## 3. Relation to the internal repository

- The internal integration environment stays canonical. This repository is the **model**. When an internal rule changes and the change is worth generalizing, rewrite it here (rewrite, do not copy and paste).
- Changes flow one way, from internal to model. Do not paste the model back into the internal repository, which is more specific.
- Do not push to a public remote until a license is chosen and `LICENSE` is added.
