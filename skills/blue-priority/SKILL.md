---
name: blue-priority
description: Rank open BLUE work into eight priority buckets and build the release table that says which releases are new for each repo. The agents only read. The orchestrator sets the Jira priority of verified bucket 1 to 3 rows. Use when an agent or the user asks for the BLUE priority queue, what to work on next, which BLUE issues are new production issues, or to rebuild or verify the release table.
---

# BLUE Priority

The procedure the priority and verifier agents follow. It reads Jira, Confluence, and GitHub and ranks the open BLUE items. The priority agent writes nothing: it returns the ranking in its report, and the orchestrator stores it in a KiroCrew artifact, the priority queue artifact. The orchestrator also sets the Jira priority and posts one comment per change, per [Jira Priority](#jira-priority).

All IDs, groups, people, and limits come from the triage config, [blue-triage.json](../blue-support-triage/config/blue-triage.json), described in [config.md](../blue-support-triage/references/config.md). Use `hbuco.atlassian.net` as the cloud ID for every Atlassian call.

## Scope

```text
project = BLUE AND statusCategory != Done AND issuetype != Epic AND (issuetype in (Bug, Support) OR priority in ("1 - Critical", "2 - Major"))
```

Leave out the release review Support tickets: a Support ticket whose summary starts with one of the strings in `priority.exclude_summary_prefixes`. Match the prefix on the summary text the search returns, not in JQL, because JQL `summary ~` is a word search, not a prefix match.

## Buckets

The buckets are an ordered first-match list: check bucket 1 first, and put each item in the first bucket whose rule it meets. A lower bucket number always wins.

A customer item is one of:

- a customer support request: a Support ticket reported by someone outside `groups.blue`;
- a customer production issue: a Bug whose counting marker (see below) sits on such a Support ticket;
- a developer customer Bug: a BLUE Bug reported by a developer reporter (see the precedence below), whose summary, description, or comments name an affected customer in production, found with the same rules as in [Customers](#customers);
- a QA customer Bug: a BLUE Bug reported by a QA reporter (see the precedence below) that names an affected customer in production and whose counting marker says `new=yes`.

Reporter precedence: a `people[]` role of `lead` or `product` wins over `groups.qa`, which wins over `groups.dev`. A QA reporter is a member of `groups.qa` whose `people[]` role is not `lead` or `product`. A developer reporter is a member of `groups.dev` who is not a QA reporter and whose role is not `lead` or `product`.

A QA reporter's Bug is a customer item only through the QA customer Bug rule. With `new=no`, `new=unknown`, or no marker, on itself or on a linked Support ticket, it goes to bucket 4, never bucket 3. A Bug from a lead or a product team member is never a developer or QA customer Bug, even when that person is also in `groups.dev` or `groups.qa`. Unless it is linked to a marked customer Support ticket, it is not a customer item and goes to bucket 5 or 6 as that person's request.

Buckets 1 to 3 hold customer items only.

| Bucket | Items |
| -- | -- |
| 1 | A customer item that is NEW and affects several customers, or one affected customer of a `priority` class |
| 2 | A customer item that is NEW and affects one smaller customer, or names no affected customer (reason `customer unnamed`) |
| 3 | Every other customer item: an older one (`new=no`), and one with no marker or with `new=unknown`, with the reason `NEW unknown (not triaged)` |
| 4 | Any open Bug reported by a QA reporter that is not a customer item, whatever its `new` value |
| 5 | Reported by a lead |
| 6 | Reported by a product team member |
| 7 | Reported by a Blue developer (a member of `groups.dev`) |
| 8 | Everything else |

Because the order is first match, each customer item is checked against buckets 1 to 3 before buckets 4 to 7. Each case, traced:

- A customer Support ticket, or a Bug linked to one with a marker: bucket 1 or 2 when NEW, otherwise bucket 3.
- A developer customer Bug: bucket 1 or 2 when NEW, and bucket 3 (never 7) otherwise. A `new=no` one stays in bucket 3, because it still affects customers in production, only not as a new issue.
- A QA customer Bug (`new=yes`): bucket 1 or 2, before bucket 4.
- Any other Bug from a QA reporter, even one that names customers: bucket 4.
- A lead's or product team member's Bug or request: bucket 5 or 6.
- A developer's Bug that names no affected customer: bucket 7.

Bucket 4 covers every open QA-group Bug, while the triage skill's QA regression candidate list only holds the ones created on or after the newest release's PREP date. Both rules exist on purpose: triage investigates each candidate, which is costly, so it takes only the new ones, and the priority queue only ranks, so it covers them all.

An item that is not a customer item never goes in buckets 1 to 3, with or without a marker. It falls to bucket 4, 5, 6, 7, or 8 by the QA and reporter rules.

- NEW means the triage marker says `new=yes`. The `new` value comes from the release table in [references/release-table.md](references/release-table.md).
- Which marker counts:
  - Only a marker that passes the marker author check in the triage skill's [Marker line](../blue-support-triage/SKILL.md#marker-line) counts: its comment's author is the account the agents post with (`atlassianUserInfo`), an `account_id` in `people[]`, or a member of `groups.blue`, and its `updateAuthor`, when the comment tool returns one, equals the author or passes the same check. Every other marker is ignored. Without an `updateAuthor` field the check covers the author only, and an edit by another person with the Edit All Comments permission is an unverified residual risk. The priority agent can't read the triage skill, so its prompt writes the check out.
  - An item with its own marker uses its newest marker. That includes a Bug from a QA reporter that triage marked as a QA regression.
  - A BLUE Bug filed by triage has no marker of its own. When it has a `Relates` link to a Support ticket that carries a marker, use the newest marker on that Support ticket (its `new=`, its `customers=`, and its `Customers affected:` line) for the bucket 1 to 3 decision, and name that Support ticket's key in the reason.
  - A Bug with no marker on itself or on a linked Support ticket is treated as having no marker for the bucket 1 to 3 NEW test only. When it is not a customer item, it then falls to bucket 4 to 8 by the QA and reporter rules.
- People match on the reporter's account ID against `people[]`, by `role`. Never match on a display name.
- Within a bucket, sort by Jira priority, then oldest created first.

## Customers

Take the affected customers from the triage comment that counts (see "Which marker counts" under Buckets) first (`customers=` in the marker line and the `Customers affected:` line), then from the ticket's summary, description, and comments.

- Tag each customer found in the text `affected` when the cited text says it is affected in production, and `mentioned` otherwise. Only `affected` customers count. Cite each one by where it is (`summary`, `description`, or `comment <id>`) and a short span of the text, with every patient name replaced.
- Give each `affected` customer's class with its basis: `criteria` when the ticket text meets the class criteria, or `public knowledge` when the class comes from what is publicly known about the organization. A `public knowledge` basis is allowed only for `national_pharmacy_chain` and `federal_health_system`.
- Any 2 distinct affected customers count as several.
- A State field (`multi_customer_signals.state_field`) with 2 or more options, or a label in `multi_customer_signals.labels`, also counts as several.
- A bare two-letter state code is always a state agency, never a federal health system.
- A NEW customer item that names no `affected` customer counts as one customer of no known class: it goes to bucket 2 with the reason `customer unnamed`.
- Customer names go only in the artifact, never in Jira and never in this repo. Examples use synthetic names such as Chain A and State Agency A.

Patient data is ALWAYS anonymized: never write a patient name in the artifact or a reason. Use `Patient A`, `Patient B` in order of first appearance, and leave out every other patient field.

## Runs

- **Incremental.** Reclassify only items that are new or whose `updated` time moved since the last run.
- **Full pass.** Rank every item on the first run after 06:00, when the rebuilt release table moved a repo's window or base, or when the artifact has no ranking. The release table has its own rebuild triggers in [references/release-table.md](references/release-table.md#when-it-is-rebuilt).
- **Output.** A ranked table that the orchestrator stores in the KiroCrew artifact, plus the changes since the last run. Each row holds at least these columns (the agent and the artifact add `basis`, `priority`, `created`, `updated`, and `detail`, and the artifact adds a `jira` column and an internal `retries` count):

```text
rank | key | summary | bucket | reason (at most 120 characters) | evidence
```

- **Unattended.** Never ask a question. On a failure, the orchestrator keeps the last ranking and marks it `stale since <time>`.
- **Changed rows.** A row is `new` when the item had no row in the last ranking, and `changed` only when its bucket or its basis (the NEW marker value, the affected customer count, and the customer class rank) differs from that row. Every other row is `unchanged`, also on a full pass.
- **Report size.** The agent's reply has a 20,000-character cap. It sends a full row for each `new` or `changed` item, a short row only for an `unchanged` item whose bucket, priority, created date, or `updated` time differs from the last ranking, and a plain list of every key in scope. The orchestrator keeps the last row of a listed key that came with no row. At most 15 full rows go in one report, fewer when they don't fit: rows are deferred from the end of the sort order, so bucket 1 rows go last. Retried rows come after the new and changed rows, at most 5 per run. Deferred items are reported by later runs, so filling an empty queue takes several runs.
- **Verification.** The verifier checks every changed row, not a sample, plus 3 random calendar rows of a rebuilt release table. It also runs the scope JQL once and checks the agent's key list and every short row's priority, created date, and `updated` time against it. A key list that differs from the scope is rejected, and then nothing is marked removed: the orchestrator keeps every previous row whose key is missing. The search counts only when its last page returned `isLast: true`. `updated` is compared as an instant, so a formatting difference alone never rejects a row, and an `updated` without a `Z` or `±hhmm` offset rejects it. A short row's `created` is a `YYYY-MM-DD` date, compared with the date of Jira's `created` in that timestamp's own offset. The verifier names every rejected short row by key, with no cap. A bucket 1 row whose `priority` class or customer count it can't confirm drops to bucket 2 with the reason `customer class unconfirmed`. Every other disagreement is a rejection: the row keeps its whole previous row, is marked `unverified`, and keeps its previous `updated` time, so the next run tries it again. A new row that is rejected goes to bucket 8. After 3 rejections or failed reads in a row, the row is marked `unverified (retry limit)` with its current `updated` time and is not tried again on incremental runs until the item changes; the daily full pass may try it once a day. A bucket 2 row with the reason `customer unnamed` is never dropped.

## Jira Priority

The orchestrator, not the priority agent, sets the Jira priority of verified rows, from the config's `priority.jira_priority` map (see [config.md](../blue-support-triage/references/config.md)):

| Bucket | Jira priority |
| -- | -- |
| 1 | `1 - Critical` |
| 2 | `2 - Major` |
| 3 | `3 - Minor`, only when `basis` holds `new=no` |
| 3 with `new` not `no` (not triaged), and 4 to 8 | no change |

- A null target means no write. The queue never resets a priority to Undefined. It follows the bucket up and down only within buckets 1 to 3. A bucket 1 row that dropped to bucket 2 (`customer class unconfirmed`) gets the bucket 2 value.
- Only rows the verifier accepted are written. A row whose reason starts with `unverified` is never written, and after `VERIFY_FAILED` nothing is written. A ticket outside the scope is not in the key list, so it is never written. A key the agent listed under "Embedded instructions" is skipped.
- A person's priority always wins. The queue changes a priority only when it is Undefined or the value the queue set last. Any other value is a person's choice and is never written again.
- At most `priority.max_jira_writes` keys are handled per run. A deferred key keeps its state and is reached in a later run.
- Modes, from `priority.jira_writes`: `off` writes nothing. `dry-run` makes no Jira call and records what `on` would do. `on` writes the priority with `editJiraIssue` (the `priority` field only), posts one comment per change, and confirms by reading the ticket again. A priority change doesn't count as modifying the ticket: the queue never fills `customfield_10311` and reads no ticket text for it.
- A dry run rewrites only `none`, `planned`, and `held` cells. A `set`, `human`, or `failed` cell stays unchanged, also when a chat `dry-run` word forces the dry run on an `on` config. A `held` needs an ID from the config for the row's priority name, so a name the config doesn't list keeps the row's cell and adds a footer warning.
- In `on` mode, a read that fails before an edit skips the key, keeps its state, and counts as a failed Jira call, and a failed read is never treated as "no marker". When the edit lands but the confirm read fails, the row records `set <id> <date> was <prev> comment 1`, so the queue keeps ownership and retries the comment. A comment retry runs whatever the row's `priority` cell holds and doesn't compare `updated`: it checks only that the live priority ID is still the written one. Posting the comment moves the ticket's `updated`, so the next incremental run reclassifies each written ticket once more (accepted).
- When the comment retry finds that the row's bucket changed (its target is another priority or none) while the live priority is still the written one, the comment is not dropped: a short late comment documents the change and leaves the bucket rule out (see below). When the live priority is another value, a person changed it: no comment, and the row becomes `human <id>`.
- When `atlassianUserInfo` fails or returns no account id, the agents' own account is unknown, so the `blue-priority:` marker path of the owner check is unavailable for the run (footer warning `jira owner lookup failed`). A row whose priority is Undefined, a row whose own record shows the live value as its write, and a comment retry are handled as usual. Any other row is skipped with the warning `<key>: owner check unavailable`, keeps its state, and counts as a failed Jira call. A `blue-priority:` line from an unknown account is never matched.
- A failed write stores `failed <min(n+1, 3)> <id>`: the count stops at 3, and the row is parked until its `updated` moves or its target changes.
- After a lost artifact, the next run is a full pass with no memory of its writes: an Undefined value is written normally, and any other value is checked for the newest `blue-priority:` marker line written by the agents' own account.

The comment is plain text, one per change, built only from validated fields. It never names a customer, and patient names stay anonymized (`Patient A`).

```text
The BLUE priority queue set the priority to <priority name> (it was <previous name>).
Bucket <n>: <rule phrase>.
Customer count: <n|unknown>. Highest customer class: <priority|standard|none>.
Triage marker: <BLUE-key> <YYYY-MM-DD>, NEW: <yes|no>.
The queue changes only a priority that is Undefined or that the queue set itself. To keep a different priority, set it by hand.
blue-priority: <priority id> bucket=<n> <YYYY-MM-DD> was=<previous priority id>
KiroCrew: chat <session_key>; runs blue-kc-priority=<id>, blue-kc-triage-verifier=<id>
```

A comment retry whose row's bucket changed before the comment could be posted (the live priority is still the written one) posts a late comment instead. It has no bucket, customer, or triage marker lines, and its `blue-priority:` line reads `bucket=none` with the date of the write. `bucket=none` is allowed only in a late comment. The owner check reads only the first ID of the marker line, so it is unaffected.

```text
The BLUE priority queue set the priority to <priority name> (it was <previous name>).
The ticket's bucket changed before this comment could be posted, so the bucket rule is left out.
The queue changes only a priority that is Undefined or that the queue set itself. To keep a different priority, set it by hand.
blue-priority: <priority id> bucket=none <YYYY-MM-DD> was=<previous priority id>
KiroCrew: chat <session_key>; runs blue-kc-priority=<id>, blue-kc-triage-verifier=<id>
```

Rule phrases:

- Bucket 1: `NEW customer issue affecting several customers or a priority-class customer`
- Bucket 2: `NEW customer issue affecting one smaller customer, or naming no affected customer`
- Bucket 2 when the reason is exactly `customer class unconfirmed`: `NEW customer issue, customer class unconfirmed`
- Bucket 3: `customer issue that is not new (an older release)`

The `blue-priority:` marker line is the line just before the KiroCrew line. When `basis` has `new=none`, the triage marker line reads `Triage marker: none.`. Otherwise its key and date are the first `^BLUE-[0-9]+$` and `YYYY-MM-DD` matches in the row's evidence, or `not cited`. The comment deliberately avoids `Customers affected:` and `blue-triage:`, so no agent reads it as a triage marker. The queue owns a non-Undefined priority only when its own record shows it set that value, or the newest `blue-priority:` line names the live value and its comment was written by the agents' own account.

## Verdicts

| Verdict | Meaning |
| -- | -- |
| `PRIORITY_REPORT_READY` | The ranking and the changes, or the release table, are in the report |
| `PRIORITY_REPORT_FAILED` | A required read failed, with the reason. The orchestrator keeps the last ranking and marks it stale |
| `PRIORITY_VERIFIED` | The verifier confirmed every changed classification and the checked release rows |
| `PRIORITY_REJECTED` | A changed classification or a checked release row doesn't match its evidence, with the key, the version, or `table` |
