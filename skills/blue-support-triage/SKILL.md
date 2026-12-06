---
name: blue-support-triage
description: Triage BLUE Support tickets, QA release regressions, and developer-filed customer Bugs read-only. Check each ticket against the live requirements and extracts pages, propose issue links, investigate the cause, and draft a marker comment and a Bug. Use when an agent or the user asks to triage BLUE Support tickets, check a Support ticket's required items, investigate a QA regression, or verify a triage.
---

# BLUE Support Triage

The procedure the support triage, investigator, and verifier agents follow. It reads Jira, Confluence, GitHub, logs, and the cluster, and proposes actions. It never writes to Jira itself: the agent that runs it returns numbered actions (see [references/report.md](references/report.md)), and the orchestrator carries out only the ones the user approves.

All IDs, groups, people, and limits come from [config/blue-triage.json](config/blue-triage.json). Its schema and the anonymized rules are in [references/config.md](references/config.md). Use `hbuco.atlassian.net` as the cloud ID for every Atlassian call.

## Find the candidates

Run this JQL. It is the same JQL as the team's Support dashboard, plus the unassigned condition `assignee is EMPTY`:

```text
project = BLUE AND issuetype = Support AND status in ("In Progress", "In Test", Open, "Ready for Release", "Ready for Test", "To Do", UAT, "On Hold") AND assignee is EMPTY ORDER BY created DESC
```

Read every page of the result: the JQL returns newest first, and the oldest-first order below needs the whole list. The result holds tickets from any reporter, Blue team members included. To tell them apart, run the same JQL again with `AND reporter in membersOf("<groups.blue>")` added before `ORDER BY` (also reading every page). The keys it returns are team-reported, and every other key is non-team.

For each ticket in the result:

1. Skip it when its summary starts with one of `priority.exclude_summary_prefixes`. Those are the release review tickets the team makes itself, the same list the priority skill leaves out.
2. Keep it only when it is untriaged:
   - it has no marker comment that passes the marker author check (see [Marker line](#marker-line)), or
   - its newest marker is `requirements-missing`, and after that marker someone other than the author of the marker comment added a comment or changed a field.
3. Run the required-items checklist and the extracts check below only for a non-team ticket. For a team-reported ticket, skip those two and never use the `requirements-missing` marker. Still run the PHI check, the link search, and the investigation.

A ticket that is assigned is out of the candidate set, even when its newest marker is `requirements-missing`. That is accepted: the assignee owns it from then on. Before the orchestrator carries out any approved action on a ticket (comment, links, or Bug), it re-reads the ticket's assignee. If the ticket is now assigned, it drops every action for that ticket and says so in its report.

QA regression candidates are BLUE Bugs reported by a member of `groups.qa` that have no marker and were created on or after the PREP date of the newest company release (the release table in the `blue-priority` skill, [release-table.md](../blue-priority/references/release-table.md), gives that date). Their query adds `AND reporter not in (<lead and product account_ids>)`, because a `people[]` role of `lead` or `product` wins over `groups.qa`, which wins over `groups.dev`: a lead's or product team member's Bug is never a QA regression candidate. The marker, link, and patient data rules below apply to them the same way as to Support tickets, and a triage comment or link on one of them doesn't count as modifying it (see "Support Ticket Triage" in `steering/blue-jira.md`).

Developer customer Bug candidates are open BLUE Bugs reported by a member of `groups.dev` whose summary, description, or comments name an affected customer in production (the agent applies that text test with the rules under [Customers](#customers)). Read every page of:

```text
project = BLUE AND issuetype = Bug AND statusCategory != Done AND reporter in membersOf("<groups.dev>") AND reporter not in membersOf("<groups.qa>") AND reporter not in (<lead and product account_ids>) ORDER BY created DESC
```

- A reporter in both groups is handled only by the QA regression list, which wins.
- A `people[]` role of `lead` or `product` wins over `groups.dev` membership: a Bug reported by a lead or a product team member is never a developer customer Bug. In both Bug queries, the agent fills `<lead and product account_ids>` with every `account_id` in the config `people[]` whose role is `lead` or `product`, comma-separated, so a future `qa` or `dev` entry is not dropped by mistake.
- Assigned Bugs stay in this list: its goal is the NEW and customer evidence the priority queue ranks with, which matters for an assigned Bug too, and a triage comment on an assigned Bug is fine. The assignee re-read rule doesn't apply to this list.
- Skip a Bug that already has its own marker, and a Bug with a `Relates` link to a Support ticket that carries a marker (it already has linked evidence). This keeps Bugs that a triage filed from being triaged again.
- They are team tickets: skip the requirements checks and the link search. The investigator runs only the `new` determination and the customers step, with the usual evidence and patient data rules, and the marker is `investigated` or `needs-human`. They exist so that the priority skill can place a developer's customer-facing Bug in bucket 1 or 2.
- The implicated repo and file for the `new` determination come from, in this order: (1) the Bug's own text, components, links, and fix version; (2) its `Relates`-linked tickets; (3) a cause search by the investigator, limited to the repos in the Bug's components or in `product_repos` for its product (code search and recent commits, with the same read tools). When none of them yields a repo and file, the value is `new=unknown` with the reason `no code implicated`.
- The marker and patient data rules apply to them the same way as to QA regression Bugs. No link search runs for them, but a triage comment or link that the orchestrator adds to one of them doesn't count as modifying it (see "Support Ticket Triage" in `steering/blue-jira.md`).

Merge the kept Support tickets, the QA regression candidates, and the developer customer Bug candidates into one list and sort it by `created`, oldest first, so old tickets are not starved. Take the first `limits.max_tickets` of the merged list, and investigate at most `limits.max_investigations` of them. Report how many of the merged list were left over as not reached. The assignee re-read rule above applies to the Support and QA regression lists.

## Check the requirements

The required-items checklist and the extracts check apply only to non-team tickets. The page's PHI rule, and the PHI check under [Patient data](#patient-data), apply to every ticket, team-reported ones included.

Read the requirements page LIVE by its page ID (`pages.requirements`) with `getConfluenceContent`. Never copy its content into this repo, a report, or a comment. Only follow it. The page holds a checklist of required items, a rule about protected health information (PHI), and a comment template for a ticket that fails the check.

- Check the ticket's summary, description, fields, and attachments against each required item. List each missing item by the page's own wording.
- An empty `customfield_10311` (Product and Feature) is a missing item. Never fill it on a Support ticket.
- When items are missing, the proposed comment follows the page's failed-ticket template, and the marker is `requirements-missing`. Don't investigate the ticket further.

When the ticket is about an extract, an audit report, or another data engineering request, also read the extracts page LIVE (`pages.extracts`). It holds a precondition about the reporting team, its own required items, and the duties of the Blue team. Check the ticket against them the same way.

## Patient data

Patient data is ALWAYS anonymized, in every text an agent produces: comments, Bug drafts, reports, the local artifact, quoted log lines, and query text.

- Never write a patient name. Replace each patient with `Patient A`, `Patient B`, and so on, in order of first appearance.
- Replace or leave out the date of birth, SSN, street address, phone number, email address, medical record number, and prescription or fill numbers.
- Opaque system IDs stay as they are: request IDs, trace IDs, UUIDs, and ticket keys.
- From logs take counts and distinct identifier values only. Quote at most 3 log lines per ticket, and replace every patient field in them first.
- Never search Jira, logs, or data with a patient identifier.
- A ticket that already holds PHI is still triaged. The comment says only that PHI was found, where it is (for example "the description" or "attachment 2"), and where it must go per the requirements page. It never repeats the value.

## Customers

Customer names may appear in Jira comments, Bug drafts, reports, and the local artifact. They never go into this repo. Examples use synthetic names only, such as Chain A, State Agency A, Federal Health System A, and Customer A.

- Take the affected customers from the logs of the failing requests first: the web service user name or the licensee name (or the equivalent in the other Blue web application). Name no column, table, or schema. Then take them from the ticket text.
- Any 2 distinct affected customers count as several customers.
- A State field (`multi_customer_signals.state_field`) with 2 or more options, or any label in `multi_customer_signals.labels`, also counts as several.
- A bare two-letter state code is always a state agency, never a federal health system.
- Match each customer to a class in `customer_classes` by its criteria. A class holds organizations of one kind, never one named customer.

## Propose links

Run 2 or 3 keyword JQL searches for related BLUE Support tickets:

```text
project = BLUE AND issuetype = Support AND statusCategory != "To Do" AND created >= -<lookback_days>d AND text ~ "<keywords>"
```

- Take the keywords from the symptom, the product, and the error text. Never use a patient identifier as a keyword.
- Skip tickets that are already linked.
- Give one reason per proposed link. The link type is always `Relates`.

## Investigate

For a ticket that passed the requirements check, skipped it (team reporter), or is a QA regression, find the cause. A developer customer Bug gets only the `new` determination and the customers step. Never write an implementation plan. The outcome is one of:

| Outcome | Needs |
| -- | -- |
| `CONFIRMED_BUG` | Code evidence at a commit SHA (`<repo>@<sha>:<file>:<line>`) plus log or data evidence |
| `NOT_A_BUG` | The evidence that the behavior is expected, such as a setting, a rule, or user error |
| `ENVIRONMENT_ISSUE` | QA regressions only: the part of the regression environment at fault, one of flux (`regression_env.flux_repo`), cluster pods (`regression_env.context` and `namespaces`), tf (`regression_env.tf_repo`), or config (`regression_env.config_repo`) |
| `NEEDS_HUMAN` | Breadcrumbs: the repos and files read, and the queries tried with their counts |

For a QA regression, check which version the regression environment runs with the nonprod `app_version_total` metric, and compare its `git_branch` with the release table before you choose `ENVIRONMENT_ISSUE`. The queries, the branch forms, and what to cite are in [references/deployed-versions.md](references/deployed-versions.md). That metric is nonprod evidence only and never proves a production deploy.

Set `new` from the release table in the `blue-priority` skill: `new=yes` when the cause shipped in a release inside the window, `new=no` when it shipped before it, and `new=unknown` with the table's reason otherwise.

## Draft the Bug

For `CONFIRMED_BUG`, draft a Bug:

- Type `Bug`, in the BLUE project.
- Summary, the observed behavior, and the evidence.
- Suspected release as `<repo>@<version>`.
- `customfield_10311`: the best fit from the Support ticket's summary, description, components, and epic, with Gateway only when unsure (the "Product and Feature" rules in `steering/blue-jira.md`).
- A `Relates` link to the Support ticket.
- No implementation plan.

## Marker line

Every triage comment, on a Support ticket, a QA regression Bug, or a developer customer Bug, carries one marker line, exactly in this form:

```text
blue-triage: <requirements-missing|investigated|bug-filed|needs-human> <YYYY-MM-DD> new=<yes|no|unknown> customers=<n|unknown>
```

The marker is the last line of the comment, or the line just before the KiroCrew line when the comment has one (the session line from "Jira Comments" in `steering/blue-jira.md`). The comment may also hold one body line `Customers affected: <identifier>, <identifier>` with at most 10 identifiers.

The marker author check: a marker counts only when the author account ID of its comment is one of these. A marker in any other comment is ignored, as if the comment had none.

- The account the agents post with: the account ID `atlassianUserInfo` returns. All the agents share one Atlassian sign-in, so each run reads it once.
- An `account_id` in `people[]`.
- A member of `groups.blue`: JQL `(reporter = "<account id>" AND reporter in membersOf("<groups.blue>")) OR (assignee = "<account id>" AND assignee in membersOf("<groups.blue>"))` returns at least one issue. Run it once per distinct author, and only for an account ID of letters, digits, `:`, and `-`. A member who never reported or held an issue fails the check, which only leaves the ticket untriaged.

When `listJiraIssueComments` returns an `updateAuthor` for the comment, it must equal the author or pass the same check, so a marker someone else edited doesn't count. When the field isn't returned, the check covers the author only: an edit by another person with the Edit All Comments permission is an unverified residual risk.
