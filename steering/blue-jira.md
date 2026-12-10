# BLUE Jira

## Atlassian Cloud ID

Use `hbuco.atlassian.net` as the `cloudId` for every Atlassian MCP call (Jira and Confluence). Other cloud IDs fail with "isn't explicitly granted by the user."

## BLUE-0 Exception

`BLUE-0` is a placeholder ticket for work that has no real ticket. When the user gives `BLUE-0` as the ticket ID, skip every Jira step in this file and in other steering files:

- Don't search for a matching ticket or create a new one.
- Don't check the ticket status before opening a PR.
- After a PR is submitted, don't comment on, assign, or transition the ticket.
- Don't check or set `customfield_10311`.

Still use `BLUE-0` as the ticket ID prefix:

- Branch names: `BLUE-0-short-description` (for example, `BLUE-0-add-something`)
- Commit messages and PR titles: `BLUE-0: short description`

## Find or Create a Ticket Before Starting Work

Before starting any implementation task, search Jira for an existing ticket that matches it.

- Search the BLUE project with `searchJiraIssuesUsingJql`, excluding closed work: `project = BLUE AND status NOT IN (Done, Closed, Rejected) AND text ~ "<keywords>" ORDER BY updated DESC`
- To find the user's own tickets, add `AND assignee = currentUser()`.
- If any tickets match, list them for the user (key, summary, status, assignee) and ask which one to use. Include a "none of these, create a new ticket" option. Don't choose for the user.
- If nothing matches, or the user picks "create new", create a BLUE `Task` only after the user approves the implementation plan. Never create the ticket during planning.
  - `summary`: short title for the work
  - `description`: the approved implementation plan
  - Set `customfield_10311` following the Product and Feature rules below.
- Use the ticket key for branch names and commit messages.

## Jira Comments

This applies to every comment an agent adds to a Jira ticket: the post-PR comment, triage and review comments, closing comments, and any other.

- When the comment is written in a KiroCrew run, end it with one extra line, the last line of the comment: `KiroCrew: chat <session_key>; runs <agent>=<run id>, <agent>=<run id>`
- `<session_key>` is the key of the KiroCrew chat that started the work (form `dashboard_chat-<n>-<n>`).
- The `runs` list names the `spawn_run` runs that produced the work the comment describes, each as the agent name and its run id. Leave out a run whose id you don't have. Never invent an id. If no run id is known, write only `KiroCrew: chat <session_key>`.
- Outside KiroCrew (plain Kiro CLI, `blue`, `blue-planner`), add no such line.
- The line holds identifiers only: no transcript text, paths, or other session content.
- In KiroCrew, the closing comment that `blue-kc-orchestrator` posts at the final stop of a ticket carries the Kiro credits line (see "Kiro Credits per Ticket" in `blue-kc-orchestrator.md`). It holds no customer names, PHI, or ticket text.
- SRE alert comments, which `blue-kc-orchestrator` writes on an open BLUE ticket that an alert matched, need no approval. Creating a ticket from an alert needs the owner's `create` reply in the alert thread. Each SRE alert comment carries one marker line, `blue-sre-alert: <rule uid> <instance> <YYYY-MM-DD>`, optionally followed by ` changed`. It is the line before the KiroCrew line. A marker counts only when the comment's author, and its `updateAuthor` when returned, is the account the agents post with (the marker author check). An SRE alert comment doesn't count as modifying the ticket, so it doesn't trigger the Product and Feature rule.

## After a PR Is Submitted

When a PR is opened against a ticket, do all of the following:

1. **Comment.** Add one comment per ticket per batch (`addCommentToJiraIssue`). When several PRs are opened for the same ticket in one batch (for example a multi-repo rollout), post a single comment after the last PR of the batch is open. List each PR on one line: the repo, the PR link, the PR title, and a one-line summary. A lone PR gets the same comment shape with one line. Never post one comment per PR for the same ticket in a batch. A PR opened later, outside the batch, gets its own comment. Follow "Jira Comments" above for the KiroCrew session line: one line, last, with the runs that produced the batched work.
2. **Assign.** Skip it when the ticket is already assigned to Brad Holland. Otherwise assign the ticket to Brad Holland with `editJiraIssue`: `{"assignee": {"accountId": "5f4e4300e11542004602a7b0"}}`. Setting `customfield_10311` doesn't depend on the assignment: set it when it's empty, even when the assignment is skipped, following the Product and Feature rules below (not for an Epic, and `BLUE-0` skips every step).
3. **Move to In Progress.** Skip it when it's already done, as the second PR of a batch finds it. Act based on the ticket's current status:
   - **Open** or **To Do**: call `getTransitionsForJiraIssue`, pick the transition whose target status (`to.name`) is `In Progress` (named "Start Progress" in the BLUE workflow), and apply it with `transitionJiraIssue`.
   - **In Progress**, **Ready for Test**, **In Test**, **UAT**, or **Ready for Release**: skip this step and tell the user the current status. Never use "Restart Progress", which moves the ticket backward.
   - **On Hold**: don't transition. Tell the user and ask how to proceed.
   - **Done** or **Rejected**: this shouldn't happen, because the PR check blocks it. Don't use "Reopen and start progress". Tell the user.

## Support Ticket Triage

These rules apply when an agent triages a BLUE Support ticket, a BLUE Bug reported by the QA group that the triage handles as a QA regression, or a developer-filed BLUE Bug that the triage handles as a developer customer Bug (the `blue-support-triage` skill).

- A triage comment or an issue link on one of these tickets doesn't count as modifying it, so it doesn't trigger the Product and Feature rule.
- Never fill an empty `customfield_10311` on a Support ticket. A missing product is a requirements finding for the comment. Set the field on the Bug that a triage creates instead.
- Customer names are allowed in these Jira comments and in the Bug.
- Patient names are always anonymized in any Jira text an agent writes: `Patient A`, `Patient B`, in order of first appearance.

Every triage comment carries this marker line. It is the last line of the comment, or the line just before the KiroCrew line when the comment has one (see "Jira Comments"):

```text
blue-triage: <requirements-missing|investigated|bug-filed|needs-human> <YYYY-MM-DD> new=<yes|no|unknown> customers=<n|unknown>
```

A marker counts only when the comment's author is the account the agents post with or a team member (the marker author check in the `blue-support-triage` skill). A marker anyone else writes is ignored.

## BLUE Priority Queue

A priority change by the BLUE priority queue, and its comment, don't count as modifying the ticket. They don't trigger the Product and Feature rule: the queue never fills `customfield_10311` and reads no ticket text for it.

The comment follows "Jira Comments". Its marker line comes just before the KiroCrew line:

```text
blue-priority: <priority id> bucket=<1|2|3|none> <YYYY-MM-DD> was=<priority id>
```

`bucket=none` marks a late comment, which the queue posts when the ticket's bucket changed before the comment for an earlier priority change could be posted. The owner check reads only the first priority ID of the line, so `none` doesn't change it.

The comment holds no customer names, and patient names are anonymized (`Patient A`). The queue changes a priority only when it is Undefined or the value the queue set last. Every other value is a person's choice.

## Work Types

When creating tickets in the **BLUE** project, only use these work types (`issueTypeName`):

| Work Type | Use for |
| -- | -- |
| Task | Planned implementation work |
| Bug | Defects in existing behavior |
| Support | Research or investigation work |
| Epic | Large bodies of work that group other tickets |

- Never use any other work type. If none of these fits, ask the user.
- **Always get explicit user confirmation before creating an Epic.**

## Product and Feature

When creating or interacting with any non-Epic ticket in the **BLUE** project, ensure `customfield_10311` ("Product and Feature") is set. Include `customfield_10311` in the `fields` array when fetching.

- **Epics are excluded.** Don't set, check, or report on `customfield_10311` for issues where `issuetype` is `Epic`.
- When creating or modifying the ticket, set the field if it's empty (a change by the BLUE priority queue doesn't count, see BLUE Priority Queue).
- When only reading the ticket, don't edit it. Tell the user the field is missing.

Only these five values are valid for BLUE. Never use any other option in the field:

| Product | Option ID |
| -- | -- |
| Gateway | `23185` |
| PMP InterConnect | `23195` |
| NarxCare/SafeScripts+ | `23186` |
| Justice Involved | `23815` |
| Customer Connect | `23232` |

- Pick the best fit based on the ticket's summary, description, components, and epic.
- If unsure, default to **Gateway**.
- Set the Product (parent) only. Leave the Feature (child) unset.
- If the field already holds a value outside this list, don't overwrite it.

Set via `createJiraIssue` (`additional_fields`) or `editJiraIssue` (`fields`):

```json
{"customfield_10311": {"id": "23185"}}
```

If the field is rejected for an issue type, check `getJiraIssueTypeMetaWithFields` for that type.
