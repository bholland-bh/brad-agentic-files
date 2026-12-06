---
name: blue-priority
description: Rank open BLUE work into eight priority buckets and build the release table that says which releases are new for each repo. Read-only, no Jira writes. Use when an agent or the user asks for the BLUE priority queue, what to work on next, which BLUE issues are new production issues, or to rebuild or verify the release table.
---

# BLUE Priority

The procedure the priority and verifier agents follow. It reads Jira, Confluence, and GitHub, ranks the open BLUE items, and writes the ranking to a KiroCrew artifact. It never writes to Jira.

All IDs, groups, people, and limits come from the triage config, [blue-triage.json](../blue-support-triage/config/blue-triage.json), described in [config.md](../blue-support-triage/references/config.md). Use `hbuco.atlassian.net` as the cloud ID for every Atlassian call.

## Scope

```text
project = BLUE AND statusCategory != Done AND issuetype != Epic AND (issuetype in (Bug, Support) OR priority in ("1 - Critical", "2 - Major"))
```

Leave out the release review Support tickets: a Support ticket whose summary starts with one of the strings in `priority.exclude_summary_prefixes`. Match the prefix on the summary text the search returns, not in JQL, because JQL `summary ~` is a word search, not a prefix match.

## Buckets

Each item goes in the first bucket that fits:

| Bucket | Items |
| -- | -- |
| 1 | A NEW production issue affecting several customers, or one affected customer of a `priority` class |
| 2 | A NEW production issue affecting one smaller customer |
| 3 | A customer support request. Also older production issues, and items with no marker or with `new=unknown`, with the reason `NEW unknown (not triaged)` |
| 4 | A QA release regression reported by a member of `groups.qa` |
| 5 | Reported by a lead |
| 6 | Reported by a product team member |
| 7 | Reported by a Blue developer (a member of `groups.dev`) |
| 8 | Everything else |

- NEW means the triage marker says `new=yes`. The `new` value comes from the release table in [references/release-table.md](references/release-table.md).
- Which marker counts:
  - An item with its own marker uses its newest marker. That includes a Bug reported by a member of `groups.qa` that triage marked as a QA regression.
  - A BLUE Bug filed by triage has no marker of its own. When it has a `Relates` link to a Support ticket that carries a marker, use the newest marker on that Support ticket (its `new=`, its `customers=`, and its `Customers affected:` line) for the bucket 1 to 3 decision, and name that Support ticket's key in the reason.
  - A Bug with no marker on itself or on a linked Support ticket is treated as having no marker.
- People match on the reporter's account ID against `people[]`, by `role`. Never match on a display name.
- Within a bucket, sort by Jira priority, then oldest created first.

## Customers

Take the affected customers from the triage comment that counts (see "Which marker counts" under Buckets) first (`customers=` in the marker line and the `Customers affected:` line), then from the ticket's summary, description, and comments.

- Any 2 distinct affected customers count as several.
- A State field (`multi_customer_signals.state_field`) with 2 or more options, or a label in `multi_customer_signals.labels`, also counts as several.
- A bare two-letter state code is always a state agency, never a federal agency.
- Customer names go only in the artifact, never in Jira and never in this repo. Examples use synthetic names such as Chain A and State Agency A.

Patient data is ALWAYS anonymized: never write a patient name in the artifact or a reason. Use `Patient A`, `Patient B` in order of first appearance, and leave out every other patient field.

## Runs

- **Incremental.** Reclassify only items that are new or whose `updated` time moved since the last run.
- **Full pass.** Rank every item and rebuild the release table on the first run after 06:00, or when a release PROD date passes.
- **Output.** A ranked table in a KiroCrew artifact, plus the changes since the last run:

```text
rank | key | summary | bucket | reason (at most 120 characters) | evidence
```

- **Unattended.** Never ask a question. On a failure, keep the last ranking and mark it `stale since <time>`.

## Verdicts

| Verdict | Meaning |
| -- | -- |
| `PRIORITY_REPORT_READY` | The ranking and the changes are written |
| `PRIORITY_REPORT_FAILED` | A required read failed, with the reason. The last ranking is kept and marked stale |
| `PRIORITY_VERIFIED` | The verifier confirmed the sampled rows and the release table |
| `PRIORITY_REJECTED` | A sampled row or release row doesn't match its evidence, with the rank |
