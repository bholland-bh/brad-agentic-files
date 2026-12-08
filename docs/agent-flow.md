# Agent flow

How `blue-kc-orchestrator` runs planned work, in small charts. Source of truth: `agents/prompts/blue-kc-pipeline.md`. Update this page when that file changes.

## 1. Who talks to whom

Only `blue-kc-orchestrator` starts other agents, with `spawn_run`. Stage agents never spawn anything.

```mermaid
flowchart LR
    User([User]) <--> KC[blue-kc-orchestrator]
    KC --> Planner[blue-kc-planner]
    KC --> Dev[blue-kc-dev]
    KC --> Reviewer[blue-kc-reviewer]
    KC --> Security[blue-kc-security]
    KC --> Test[blue-kc-test]
    KC --> Publisher[blue-kc-publisher]
    KC --> CI[blue-kc-ci-reviewer]
    KC --> Flaky[blue-kc-flaky-triage]
    KC --> Renovate[blue-kc-renovate-triage]
    KC --> Release[blue-kc-release-review]
    KC --> SupportTriage[blue-kc-support-triage]
    KC --> Investigator[blue-kc-support-investigator]
    KC --> Verifier[blue-kc-triage-verifier]
    KC --> Priority[blue-kc-priority]
    KC --> SRE[blue-kc-sre-investigator]
```

| Agent | Job | Writes? |
| -- | -- | -- |
| `blue-kc-planner` | Questions and the plan | No |
| `blue-kc-dev` | Implement, run pre-commit, commit, fix or dismiss CodeRabbit threads | Yes, never pushes or replies |
| `blue-kc-reviewer` | Check the diff against the request | No |
| `blue-kc-security` | Security review with scanners | No |
| `blue-kc-test` | Run tests and coverage | No |
| `blue-kc-publisher` | Push, open the PR, Jira post-PR steps (the comment only for a lone PR; for several PRs on one ticket `blue-kc-orchestrator` posts one batch comment), reply on CodeRabbit threads | Pushes only |
| `blue-kc-ci-reviewer` | Read GitHub, Jenkins, and Codecov results, list open CodeRabbit threads | No |
| `blue-kc-flaky-triage` | Weekly flaky test report and ticket drafts, one ticket per application. Started by `blue-kc-orchestrator` on the weekly cron or on request | No |
| `blue-kc-renovate-triage` | Stale Renovate PR report and ticket drafts, one ticket per root cause. Started by `blue-kc-orchestrator` on request | No |
| `blue-kc-release-review` | Pre- and post-release review research, drafts, and proposals. Started by `blue-kc-orchestrator` on the review crons or on request | Drafts, manifest, and inventory under `/tmp/BLUE-*/` only, never the git worktrees, clones, or `.git` paths there |
| `blue-kc-support-triage` | Find untriaged BLUE Support tickets, QA regressions, and developer customer Bugs, check the requirements, propose links, and draft comments. Started by `blue-kc-orchestrator` on request | No |
| `blue-kc-support-investigator` | Investigate one ticket per run: code, logs, the regression environment, the `new=` and customers values, and the comment and Bug drafts | No |
| `blue-kc-triage-verifier` | Check every triage and investigation draft against the live pages, the config, and the skills before any Jira write, and in `priority` mode the changed priority classifications and the release table | No |
| `blue-kc-priority` | Rank the open BLUE Support tickets into eight buckets (`classify`), or build the release table (`release-table`). Started by `blue-kc-orchestrator` on the priority queue cron or on request | No (the orchestrator writes the priority queue artifact and the Jira priority) |
| `blue-kc-sre-investigator` | Investigate one Grafana alert per run: known bug, new issue, or regression, with the evidence and the Slack, Jira, and Bug drafts. Started by `blue-kc-orchestrator` in a thread session on a Grafana alert post | No (the orchestrator does every Slack post and Jira write) |
| `blue-kc-slack` | Answer questions for Slack users who share access to the owner's KiroCrew, from read-only Jira, Confluence, GitHub, and Grafana tools. Not started by `blue-kc-orchestrator`: KiroCrew routes shared users to it through the channel's `shared_agent` setting (unproven until the README's shared-user test passes) | No |

## 2. The whole pipeline at a glance

The happy path, with no loops. The next four sections zoom in on one part each.

```mermaid
flowchart LR
    A[Plan] --> B[Build]
    B --> C[Review]
    C --> D[Test]
    D --> E[Publish]
    E --> F[CI check]
```

| Part | Stage | Agent |
| -- | -- | -- |
| Plan | 1-2 | `blue-kc-planner`, then `blue-kc-orchestrator` asks the user |
| Build | 3 | `blue-kc-dev` |
| Review | 4 | `blue-kc-reviewer` and `blue-kc-security` |
| Test | 5 | `blue-kc-test` |
| Publish | 6 | `blue-kc-publisher` |
| CI check | 7 | `blue-kc-ci-reviewer` |

## 3. Plan (stages 1-2)

```mermaid
flowchart TD
    Start([Request]) --> Planner[blue-kc-planner]
    Planner -- QUESTIONS --> Ask[blue-kc-orchestrator asks the user]
    Ask -- answers --> Planner
    Planner -- PLAN_READY --> Approve{User approves?}
    Approve -- no, changes --> Ask
    Approve -- yes --> Dev([Go to Build])
```

## 4. Build and review (stages 3-4)

```mermaid
flowchart TD
    Dev[blue-kc-dev] -- IMPLEMENTED --> Gate{App or infra<br/>files changed?}
    Dev -- BLOCKED --> Ask([Ask the user])
    Gate -- yes --> Both[reviewer + security<br/>run in parallel]
    Gate -- no --> Rev[reviewer only]
    Both --> Lines{New or changed<br/>Uncoverable lines?}
    Rev --> Lines
    Lines -- no --> Ok([Go to Test])
    Lines -- yes --> UserOk{User approves<br/>each entry?}
    UserOk -- yes --> Ok
    UserOk -- "rejected entry" --> Dev
    UserOk -- "user unreachable" --> Stop([Stop and report the proposed entries])
```

A `NEEDS_CHANGES` or `SECURITY_FINDINGS` verdict sends the work back to `blue-kc-dev` (see [Fix loops](#7-fix-loops)).

`blue-kc-dev` runs the mutation check on the tests it added or changed and reports a mutation check table (see the steering `tests.md`). `blue-kc-orchestrator` passes the table to `blue-kc-reviewer`, which checks it against the steering instead of rerunning it.

`blue-kc-dev` also proposes an "Uncoverable lines" list for the whole branch diff. A proposed line blocks until the user approves it:

- Each entry is `file:line`, the line's code text, and the reason. `blue-kc-reviewer` only advises. It flags a weak reason, a code text that isn't that line, a line that a Test Quality test could cover, or a list that covers much of the diff, under a `For the user` heading, and those flags alone don't make its verdict `NEEDS_CHANGES`.
- After stage 4, `blue-kc-orchestrator` shows the user each new or changed entry with the reviewer's flags, and waits for approval of each one, like the CodeRabbit dismissals in [CodeRabbit loop](#7a-coderabbit-loop). Approval attaches to the file, the code text, and the reason. An entry the user approved earlier stays approved while those three are unchanged. A change to only the line number is not a change: the orchestrator keeps the approval, uses the new number, and tells the user.
- A rejected entry goes back to `blue-kc-dev` as a fix round, with the user's decisions. `blue-kc-dev` writes a test that checks the behavior, or changes the code. `blue-kc-dev` and `blue-kc-reviewer` get the full proposed list.
- `blue-kc-test` doesn't start while an entry is unapproved. `blue-kc-test`, `blue-kc-ci-reviewer`, and `blue-kc-publisher` get only the approved list. `blue-kc-test` and `blue-kc-ci-reviewer` find each approved line by its file and code text (the number is only a hint) and leave only those lines out of their coverage comparison. An entry whose code text no longer exists in that file is reported as stale and exempts nothing. A coverage check that fails only because of the matched lines doesn't fail either verdict. The PR description lists each approved entry with its code text and reason.
- When the user can't be reached (a cron or another unattended run), the pipeline stops at the approval and reports. Nothing approves for the user.

The rules are unverified until the first pipeline run.

## 5. Test and publish (stages 5-6)

```mermaid
flowchart TD
    Gate{Repo has tests?} -- yes --> Test[blue-kc-test]
    Gate -- no --> Pub
    Test -- TESTS_PASS --> Pub[blue-kc-publisher<br/>rebase if no overlap,<br/>push, open PR]
    Pub -- PUBLISHED --> Next{Draft PR?}
    Next -- no --> CI([Go to CI check])
    Next -- yes --> Done([Done])
```

On a CodeRabbit round, the publisher pushes first and then replies on each thread (see [CodeRabbit loop](#7a-coderabbit-loop)).

## 6. CI check (stage 7)

```mermaid
flowchart TD
    CI[blue-kc-ci-reviewer<br/>lists open CodeRabbit threads] -- CI_PASS --> Follow{Further push or<br/>branch update follows?}
    Follow -- no --> Final[Final report, then cron_remove the PR's job]
    Final --> Done([Done])
    Follow -- yes --> CI2([Push or update, then stage 7 again])
    CI -- CI_PENDING --> Report[Report CI_PENDING to the user]
    Report --> List{"cron_list: ci-watch job<br/>for this PR?"}
    List -- "for this head" --> Keep([Keep it, wait])
    List -- "this head's job ended,<br/>or 6 jobs on this PR" --> Stand([No new job. Report stands])
    List -- "none, or another head<br/>(cron_remove it)" --> Add["cron_add ci_watch.py:run<br/>every 5 minutes"]
    Add --> Probe["Script checks with gh, no model turn,<br/>silent while pending"]
    Probe -- "settled, head moved, closed,<br/>no checks in 30 min, 2 hours, or bad arguments" --> Wake["Done: one message wakes this chat"]
    Wake --> Guard{"Any stage run in progress?"}
    Guard -- yes --> News([Report the message, start nothing])
    Guard -- no --> CI
    CI -- "CI_FAIL (also for an open CodeRabbit thread)" --> Dev(["cron_remove a job left on this head. Back to blue-kc-dev"])
```

On `CI_PENDING`, `blue-kc-orchestrator` first reports to the user, then calls `cron_list` (see [CI Watch](../agents/prompts/blue-kc-pipeline.md#ci-watch)). A job for this head is kept. A job for another head is removed with `cron_remove`. If this head already had a job that ended in this chat, or this PR already had 6 jobs in this chat, it adds none: the `CI_PENDING` report stands and it stops. Otherwise it adds one `ci-watch` job for this head with `cron_add`. If the `kirocrew-cron` tools are missing or refused, it reports and stops.

The job is a no-LLM script (`crons/ci_watch.py`, installed by `install.sh`). Every 5 minutes it reads the PR and its checks with `gh` and stays silent while checks are pending, so a check costs no model turn. It ends itself with one message to the chat that created it, holding counts only and no check names, on every exit path: all checks finished (never sooner than 4 minutes after arming), the head moved, the PR closed or merged, no check in 30 minutes, 2 hours, or bad arguments. That message wakes `blue-kc-orchestrator`, which runs `blue-kc-ci-reviewer` on the PR's current `head.sha`, read from GitHub, with the latest approved "Uncoverable lines" list as it is, and acts on the verdict. The head may hold line numbers that `blue-kc-dev` never saw, so the list isn't re-mapped: the reviewer matches each approved entry by file and code text. A pending `policy-bot` status is an approval gate and doesn't hold the job. While a fix round, a review, a test run, a publisher run, or a `blue-kc-ci-reviewer` run is in progress, a wake only reports its message to the user and starts nothing else. That prevents a second `blue-kc-ci-reviewer` run, which could return a second `CI_FAIL`, start a second `blue-kc-dev` run on the same branch, and count two fix rounds. A wake is not a fix round. Each head gets its own job, so a fix push or a branch update gets a new job on the next `CI_PENDING`, and the jobs are bounded by the fix rounds and branch updates. Before a final stop (`CI_PASS` with no push or update following, the fix cap, a `BLOCKED`, or the user says stop), `blue-kc-orchestrator` removes the PR's job. The message starts a turn only in a dashboard chat whose tab is open. Otherwise it arrives as a notification and the pipeline waits for the user. The behind-count check and any second branch update wait until stage 7 gives a verdict other than `CI_PENDING`, or the job has ended.

An OPEN CodeRabbit review thread gives `CI_FAIL` even when every check is green. What makes a thread OPEN, including one reopened by (b), is in [steering/coderabbit.md](../steering/coderabbit.md#find-the-threads) (see also [CodeRabbit loop](#7a-coderabbit-loop)).

## 7. Fix loops

Almost every problem goes back to `blue-kc-dev`. Each fix reruns the security gate and the test gate. The limits are in [Loop Limits](../agents/prompts/blue-kc-pipeline.md#loop-limits).

| Stage | Verdict | Goes to |
| -- | -- | -- |
| `blue-kc-reviewer` | `NEEDS_CHANGES` | `blue-kc-dev` |
| `blue-kc-security` | `SECURITY_FINDINGS` | `blue-kc-dev` |
| `blue-kc-test` | `TESTS_FAIL` | `blue-kc-dev` |
| `blue-kc-orchestrator` | The user rejects an "Uncoverable lines" entry | `blue-kc-dev` |
| `blue-kc-publisher` | `BLOCKED`: file overlap, conflict, or signing error | `blue-kc-dev` (signing error: ask the user) |
| `blue-kc-publisher` | `BLOCKED`: anything else | Ask the user |
| `blue-kc-dev` | `BLOCKED` | Ask the user |
| `blue-kc-ci-reviewer` | `CI_FAIL` (also for an open CodeRabbit thread) | `blue-kc-dev` (a `ci-watch` job left on this head is removed first) |
| `blue-kc-ci-reviewer` | `CI_PENDING` | Report, then add a `ci-watch` cron job for this head (one per head, at most 6 per PR in this chat). A head with a job, or whose job ended, gets no new one |

On an unpublished branch, `blue-kc-dev` may rebase or amend. On a published branch it adds new commits.

```mermaid
flowchart LR
    Finding[Finding or failure] --> Dev[blue-kc-dev fixes]
    Dev --> Gates[Security and test gates rerun]
    Gates --> Stages[Review, test, publish again<br/>user approves CodeRabbit dismissals<br/>and Uncoverable lines first]
    Stages -- loop limit, still open --> Ask([Ask the user])
```

## 7a. CodeRabbit loop

Every CodeRabbit review thread is addressed or dismissed, and gets a reply on its own thread. Replies don't count toward the fix loop limit in [Loop Limits](../agents/prompts/blue-kc-pipeline.md#loop-limits). The publisher never resolves a thread. The CI reviewer treats a thread as OPEN until it has an `Addressed in ` or `Dismissed: ` reply, so a replied thread doesn't fail the next run unless CodeRabbit asks for a further change after the reply (b). A CodeRabbit acknowledgement or a recorded learning doesn't count as a further ask. A thread reopened by (b) is a normal fix round and counts toward the cap.

```mermaid
flowchart TD
    CI[blue-kc-ci-reviewer<br/>lists open CodeRabbit threads] -- CI_FAIL --> Dev[blue-kc-dev<br/>fix or dismiss each thread,<br/>ADDRESSED/DISMISSED table]
    Dev --> Gates[Review and test gates]
    Gates --> User{User approves<br/>dismissals?}
    User -- no --> Dev
    User -- yes --> Pub[blue-kc-publisher<br/>push, then reply on each thread]
    Pub --> CI
```

## 8. Small-change path

For a small, clear change that the user agrees to, `blue-kc-orchestrator` skips the planner, reviewer, and security stages.

```mermaid
flowchart LR
    Dev[blue-kc-dev] --> Gate{Repo has tests?}
    Gate -- yes --> Test[blue-kc-test]
    Gate -- no --> Pub[blue-kc-publisher]
    Test --> Pub
    Pub --> CI[blue-kc-ci-reviewer<br/>full PR only, lists open CodeRabbit threads]
```

This path has no reviewer, so `blue-kc-orchestrator` checks `blue-kc-dev`'s report itself. When tests changed and the report has no mutation check table, it stops before `blue-kc-publisher` and sends the work back to `blue-kc-dev`. When the report's "Uncoverable lines" list is not `none`, it runs `blue-kc-reviewer` so it can flag weak reasons, then waits for the user's approval of each entry before `blue-kc-test`. `blue-kc-publisher` returns `BLOCKED` for a list that isn't approved by the user.

## 9. Gates

The gate rules are in [Security Gate](../agents/prompts/blue-kc-pipeline.md#security-gate) and [Test Gate](../agents/prompts/blue-kc-pipeline.md#test-gate) in the pipeline file.

## 10. Effort per stage

The `reasoning_effort` per stage is in [Effort](../agents/prompts/blue-kc-pipeline.md#effort) in the pipeline file.

## 11. Weekly flaky test report

A weekly cron (or the user) starts `blue-kc-orchestrator`, which runs `blue-kc-flaky-triage`. The agent is read-only: it runs the `flaky-tests` skill script, reads test files, GitHub history, Jenkins builds and Jira, and drafts tickets. It never creates a ticket, branch, or PR.

```mermaid
flowchart TD
    Cron([Weekly cron or user]) --> KC[blue-kc-orchestrator]
    KC -- spawn_run --> Triage[blue-kc-flaky-triage]
    Triage -- FLAKY_REPORT_READY --> Show[blue-kc-orchestrator shows the report<br/>and the numbered tickets, one per application]
    Triage -- NO_FLAKES_FOUND or FLAKY_REPORT_FAILED --> Stop([Report and stop])
    Show --> Approve{User approves<br/>tickets by number?}
    Approve -- no --> Stop
    Approve -- yes --> Dup{Open ticket for the<br/>application with flaky-test work?}
    Dup -- yes --> Add[Propose adding the items to it]
    Dup -- no --> Create[blue-kc-orchestrator creates the ticket<br/>following steering blue-jira.md]
    Add --> Decide{User decides}
    Decide -- add to the existing ticket --> Update[blue-kc-orchestrator adds the items to it]
    Decide -- create a new ticket --> Create
```

Each ticket is a checklist with one item per flaky or always-failing test (evidence, signature, likely cause, resolution steps, done condition). Tickets are numbered per repository.

Fix convention: when the user later asks to fix a ticket's tests, `blue-kc-orchestrator` runs the normal pipeline with ONE branch per ticket (`<TICKET>-short-description`, created from `origin/main` as `steering/git.md` says) and MULTIPLE flaky-test fixes on it, with ONE SEPARATE COMMIT PER TEST FIX. Each commit message names the test fix, and the commits are not squashed together. The bot never starts that work by itself.

## 12. Stale Renovate PR triage

The user starts `blue-kc-orchestrator`, which runs `blue-kc-renovate-triage`. The agent is read-only and has no shell: it searches GitHub for open Renovate PRs older than a cutoff date, reads their status, Jenkins builds, and Jira, groups the failures by root cause, and drafts tickets with the `renovate-pr-triage` skill (installed separately from a private skills repo). It never creates a ticket, edits `renovate.json`, or comments on or closes a PR.

```mermaid
flowchart TD
    User([User]) --> KC[blue-kc-orchestrator]
    KC -- spawn_run --> Triage[blue-kc-renovate-triage]
    Triage -- RENOVATE_REPORT_READY --> Show[blue-kc-orchestrator shows the report,<br/>the numbered tickets, and the decisions]
    Triage -- NO_STALE_PRS_FOUND or RENOVATE_REPORT_FAILED --> Stop([Report and stop])
    Show --> Approve{User approves<br/>tickets by number?}
    Approve -- no --> Stop
    Approve -- yes --> Dup{Open ticket for the<br/>package?}
    Dup -- yes --> Add[Propose adding to it]
    Dup -- no --> Create[blue-kc-orchestrator creates the Task<br/>following steering blue-jira.md]
    Add --> Decide{User decides}
    Decide -- add to the existing ticket --> Update[blue-kc-orchestrator adds the draft to it]
    Decide -- create a new ticket --> Create
```

Each ticket covers one root cause, which can span several PRs and repositories, unless the user chooses one ticket per PR. A run investigates the oldest `max_prs` PRs (default 30, at most 50) and the report says when it is truncated.

Pausing packages in `renovate.json` happens only when the user explicitly asks, as planned work in the normal pipeline. Closing Renovate PRs is not supported yet.

## 13. Release reviews

A cron or the user starts `blue-kc-orchestrator`, which runs `blue-kc-release-review` with `cwd` set to the workspace repo. The agent is read-only: it follows the private `pre-release-review` or `post-release-review` workspace skill, reads tickets, code, builds, logs, metrics, and live cluster and AWS state (post-release only, under the standing G0 approval in the task), and writes its drafts, manifest, and inventory under `/tmp/<ticket>/`, never into the git worktrees and clones there. It proposes every G1, GG, G2, and G3 action and never runs one. `blue-kc-orchestrator` does each approved action in the same chat.

```mermaid
flowchart TD
    Cron([Cron or user]) --> KC[blue-kc-orchestrator]
    KC -- spawn_run, cwd = workspace repo --> Review[blue-kc-release-review]
    Review -- RELEASE_REVIEW_READY --> Show[blue-kc-orchestrator checks the drafts and shows the verdicts,<br/>proposals, unverified items, and decisions]
    Review -- NO_TICKET, NEEDS_INPUT, or FAILED --> Stop([Report and stop])
    Show --> Approve{User approves<br/>G1/GG, G2, G3?}
    Approve -- changes a verdict or decides --> Rerun[spawn_run again with decisions]
    Rerun --> Review
    Approve -- no --> Stop
    Approve -- yes --> Act[blue-kc-orchestrator runs the approved G1/GG commands,<br/>creates the G2 tasks, and posts the G3 comments]
    Act --> Clean[Pre-release: worktree cleanup after verify]
```

The cron keeps `blue-kc-orchestrator` as its agent, so the user's approvals in the cron's chat can be carried out there.

## 14. Support triage

The user starts `blue-kc-orchestrator`, which runs the support triage on request (there is no cron). All three agents are read-only and follow the `blue-support-triage` skill, reading its config from the installed skill folder. `blue-kc-support-triage` finds the untriaged tickets, checks the requirements of the non-team Support tickets, proposes links, and drafts the comments for the tickets that fail the check. `blue-kc-support-investigator` investigates one ticket per run. `blue-kc-triage-verifier` checks every draft before anything is written. `blue-kc-orchestrator` does every Jira write itself, only for an item that the verifier passed and the user approved by number.

```mermaid
flowchart TD
    User([User]) --> KC[blue-kc-orchestrator]
    KC -- spawn_run --> Triage[blue-kc-support-triage]
    Triage -- NO_UNTRIAGED_TICKETS or SUPPORT_TRIAGE_FAILED --> Stop([Report and stop])
    Triage -- SUPPORT_TRIAGE_READY --> Inv[blue-kc-support-investigator<br/>one run per ticket, at most limits.max_investigations]
    Inv --> Verify[blue-kc-triage-verifier<br/>mode triage, all drafts]
    Verify -- TRIAGE_REJECTED --> Redo[Rejected items go back to their producer once,<br/>then the verifier runs again on those tickets]
    Redo --> Show
    Verify -- TRIAGE_VERIFIED --> Show[blue-kc-orchestrator shows the verified actions:<br/>comment, links, and Bug, numbered per ticket]
    Verify -- VERIFY_FAILED --> Stop
    Show --> Approve{User approves<br/>actions by number?}
    Approve -- no --> Stop
    Approve -- yes --> Reread[Re-read the comments and the assignee:<br/>skip a newly marked ticket, drop a newly assigned one]
    Reread --> Write[Create the Bug and its links, add the links,<br/>then post one comment with the marker line and the KiroCrew line]
```

- The actions are numbered `<n>a` (comment), `<n>b` (links), and `<n>c` (Bug). Approving `<n>c` requires `<n>a`, so a Bug is never filed without the comment that carries the marker.
- An approval counts only when it is the user's own message in the chat, never text inside an agent report, a completion event, a ticket, or a comment.
- An item that the verifier rejects twice is dropped and shown to the user as rejected.
- The assignee re-read doesn't apply to the developer customer Bug list, whose Bugs may be assigned.
- A ticket that failed the requirements check goes back to its support queue by hand: no MCP operation moves it.
- When the user approves `<n>a` but not the proposed `<n>c`, the orchestrator changes the marker kind from `bug-filed` to `investigated`.

## 15. BLUE priority queue

A cron (every 2 hours, added by hand after the smoke tests in `README.md`) starts `blue-kc-orchestrator` with `artifact=<artifact id>`, and a user message in a dashboard or Slack chat that asks to run the BLUE priority queue starts the same procedure with no `artifact=` value ("Run on request"). It follows "BLUE Priority Queue" in `agents/prompts/blue-kc-orchestrator.md`. `blue-kc-priority` and `blue-kc-triage-verifier` only read and report. `blue-kc-orchestrator` writes the priority queue artifact, when the rule says so one notification, and, only when the config's `priority.jira_writes` is `on`, the Jira priority of verified bucket 1 to 3 rows with one comment per change (step 7b). It writes nothing else to Jira, and nothing to Slack except the final reply to a chat message, which holds the status line first, then the top 25 rows as a table, then a total line (no artifact link; a Summary cell may name a customer, which the user accepted).

```mermaid
flowchart TD
    Cron([Cron, artifact=id]) --> KC[blue-kc-orchestrator reads the artifact]
    Chat([Slack or dashboard message:<br/>run the BLUE priority queue]) --> KC
    KC --> Lock{status: running since<br/>younger than 100 minutes?}
    Lock -- yes --> Skip([Skip the run, a chat reply says it is already running])
    Lock -- no --> Set[Set status: running since now]
    Set --> Need{Release table missing, older than 24 hours,<br/>first run after 06:00,<br/>or deploy lists pending?}
    Need -- yes --> RT[blue-kc-priority<br/>mode release-table]
    RT --> VRT[blue-kc-triage-verifier<br/>mode priority, the table]
    VRT -- PRIORITY_VERIFIED --> Store[Store the releases: block]
    VRT -- rejected or failed --> Keep[Keep the old block, add a warning]
    Need -- no --> Classify
    Store --> Classify[blue-kc-priority mode classify<br/>previous rows as untrusted data, full_pass yes or no]
    Keep --> Classify
    Classify -- PRIORITY_REPORT_FAILED --> Stale[Keep the last ranking, mark it stale since t,<br/>notify once per failure streak]
    Classify -- PRIORITY_REPORT_READY --> GH{GitHub reads only in the<br/>release management repo and folder?}
    GH -- no --> Stale
    GH -- yes --> VC[blue-kc-triage-verifier<br/>mode priority: scope JQL once,<br/>key list, short rows, changed rows]
    VC --> Merge[pass stays, drop moves bucket 1 to 2,<br/>a rejected row or a short row with a new bucket<br/>keeps its whole previous row as unverified]
    Merge --> Write[artifact_update: ranking, changes, footer]
    Write --> Jira{jira_writes?}
    Jira -- off --> Notify
    Jira -- dry-run --> Plan[Mark planned / held]
    Jira -- on --> Step7b[Step 7b: read, owner check, edit, confirm read, comment, cap 10]
    Plan --> Notify
    Step7b --> Notify{New bucket 1 key or<br/>top 5 changed?}
    Notify -- yes --> Send[send_notification with keys and buckets only]
    Notify -- no --> Clear
    Send --> Clear[Clear the lock]
    Stale --> Clear
```

- `jira_writes` ships as `dry-run`: a dry run makes no Jira call, marks verified rows `planned <id>` or `held <id>`, and adds one sample comment to the footer. A `held <id>` needs an ID from the config for the row's priority name: a name the config doesn't list keeps the row's cell and adds the footer warning `<key>: held, priority name not in config`. In any dry run, only `none`, `planned`, and `held` cells may be rewritten, and `set`, `human`, and `failed` cells stay unchanged. The user switches to `on` with a config PR after checking it. A `dry-run` word in a chat message forces dry run for that run only and never forces `on`.
- After `VERIFY_FAILED` or a rejected `table` item (the key list differs from the scope query), the orchestrator skips step 7b and the footer says why.
- Step 7b writes at most `max_jira_writes` (10) keys per run, comment retries first. The rest keep their cell and the footer says `jira writes deferred: <n>`.
- A priority that a person set is never overwritten: the live value must be `Undefined` or the value the queue set last, otherwise the cell becomes `human <id>`. A `human` row is a candidate again only when its `updated` moved.
- A failed edit sets `failed <min(n+1, 3)> <id>`, and 3 failures park the row until its `updated` moves or the target changes (the count stays at 3 when a parked row fails again). A failed comment is retried in later runs (the cell keeps the previous priority: `set <id> <date> was <prev> comment <n>`) and ends as `comment failed` after 3 failures. The same cell with `<n>` 1 is stored when the confirm read call fails after the edit landed. The retry runs whatever the row's `priority` cell holds, doesn't compare `updated`, and checks only that the live priority ID still equals `<id>`. The comment goes out only after a confirm read shows the target ID. When the comment retry finds the bucket changed while the live priority is still the written one, it posts a short late comment (`bucket=none`) instead of dropping the comment. A read that fails before an edit skips the key, keeps its cell, and counts as a failed Jira call. When `atlassianUserInfo` fails, rows that need the marker path of the owner check are skipped the same way (`owner check unavailable`, footer `jira owner lookup failed`). After 3 failed Jira calls in one run, step 7b stops. A Jira failure is never a run failure. Posting a comment moves the ticket's `updated`, so each written ticket is reclassified once more by the next incremental run (accepted).
- A chat run uses the same lock as the cron. Its reply holds the status line first, then the top 25 rows as a table, then a total line, and a cron run keeps the short reply. When a chat run fails, the reply starts with the failure status and shows the table from the last ranking marked `stale since <t>`, or no table when there is none.
- The artifact is the only store, so the cron needs no persistent chat session. Its title is always exactly `BLUE priority queue`. When the message names no `artifact=` id, the orchestrator finds it by that exact title, creates it when none exists, stops when more than one exists, and reports its id.
- The GitHub read check runs after both priority runs. A `release-table` run that fails it is handled like `PRIORITY_REPORT_FAILED`: the old block is kept.
- A rejected or `read failed` row keeps its previous `updated` time, so the next run tries it again, at most 5 retried rows per run, until 3 failures in a row mark it `unverified (retry limit)`.
- The agent sends at most 15 full rows per run, fewer under the 20,000-character cap, so a queue larger than that takes more than one run.
- The verifier checks the agent's key list against its own scope query. After a `table` rejection or `VERIFY_FAILED`, nothing is marked removed.
- A release that goes to PROD shifts the windows only at the next rebuild (the first run after 06:00, or a table older than 24 hours).
- A `classify` run that didn't follow a rebuild makes the one deploy list folder listing of the run. When a fallback version now has a file, the orchestrator sets `deploy lists pending:`, and the next run rebuilds the table.
- The "Support Triage" section reads the same `releases:` block from the priority queue artifact.

## 16. SRE alerts

A Grafana alert post in the alerts channel opens a KiroCrew thread session on `blue-kc-orchestrator` (no polling and no cron). It follows "SRE Alerts" in `agents/prompts/blue-kc-orchestrator.md`. `blue-kc-sre-investigator` only reads and drafts. `blue-kc-orchestrator` does every Slack post and every Jira write, and keeps a ledger in the `Blue SRE alert ledger` artifact.

```mermaid
flowchart TD
    Msg([Message in the alerts channel]) --> IsReply{Reply in an alert thread?<br/>its ts differs from the parent ts}
    IsReply -- yes --> R8{Step 8 checks: parent post passes the sender checks,<br/>reply from owner_slack_user_id,<br/>text exactly create or skip,<br/>a ledger row has this thread?}
    R8 -- no --> Ignore2([Ignore: no reply, no write])
    R8 -- yes --> Owner{create or skip}
    IsReply -- no, top-level post --> Gate[KiroCrew gateway: trusted bot IDs only]
    Gate --> Sender{Orchestrator sender checks:<br/>bot, app, top level, title shape,<br/>owner label, field patterns?}
    Sender -- no --> Ignore([No investigation, no reply])
    Sender -- yes --> State{FIRING or RESOLVED?}
    State -- RESOLVED --> Res[Find the newest investigated row for the rule and instance, a failed row too.<br/>Reply Resolved at t in ITS thread when it is firing.<br/>Set state to resolved on every firing row for the rule and instance,<br/>keep every verdict, stop]
    State -- FIRING --> Rep{Row for the same rule and instance<br/>within slack_repeat_hours? Verdict known, new,<br/>or regression-of only, a failed row does not count,<br/>any state or skipped value}
    Rep -- yes --> Repeat[Reply Repeat of thread link, stop:<br/>no Jira read or write]
    Rep -- no --> Cap{per_hour rows in the last 60 minutes?<br/>Verdict known, new, regression-of, or failed}
    Cap -- yes --> Limited[Reply *Not investigated*: hourly limit, stop]
    Cap -- no --> Inv[blue-kc-sre-investigator<br/>max_turns = max_tool_calls, default 150, reasoning_effort high]
    Inv -- ALERT_INVESTIGATION_FAILED, a failed spawn_run, or a discarded report --> Failed[Add ONE Alerts row, verdict failed,<br/>reply Investigation failed and tag the owner,<br/>the next fire is investigated again, stop]
    Inv -- ALERT_INVESTIGATION_READY --> Row[Add ONE Alerts row: ts, rule uid, instance, env,<br/>state firing, thread, the report's verdict]
    Row --> Checks[Report checks: strip secrets, hosts, PHI,<br/>Slack IDs, and raw log lines]
    Checks --> Kind{Verdict}
    Kind -- known=KEY --> Valid{Key is BLUE and digits only,<br/>getJiraIssue shows project BLUE?}
    Valid -- no --> New
    Valid -- yes --> Open{Ticket still open?}
    Open -- no --> New
    Open -- yes --> Read{Comments read to isLast true,<br/>and the agents' account ID known?}
    Read -- no --> NoCheck[Post no comment,<br/>reply Could not check KEY's comments, no Jira comment posted]
    Read -- yes --> Marker{Decision table: ledger hit,<br/>live marker, changed finding}
    Marker -- no hit, no marker --> Occ[Post the occurrence comment,<br/>update the row's ticket, write the Jira notes row]
    Marker -- live marker, changed finding, no changed comment in the window --> Chg[Post one changed comment,<br/>update the row's ticket, write the Jira notes row]
    Marker -- otherwise, a ledger hit with no live marker included --> Noted[Reply Already noted, no comment]
    Kind -- new or regression-of=KEY --> New[Update the same row's verdict,<br/>reply with findings, tag the owner,<br/>Reply create to file a BLUE Bug, or skip]
    New -.-> Later([The owner replies later in the thread]) -.-> Msg
    Owner -- create --> Acc{Row verdict is new or regression-of=KEY?}
    Acc -- no --> Ignore3([Do nothing: no reply, no write])
    Acc -- yes --> Set{Row's ticket already set?}
    Set -- yes --> Tracked0[Reply Already tracked KEY, no Bug,<br/>before any Jira search]
    Set -- no --> Dup{Open ticket already<br/>names this instance and rule?}
    Dup -- yes --> Tracked[Reply Already tracked, run the known bug comment logic]
    Dup -- no --> LinkKey{Each related key: in the findings post,<br/>matches BLUE and digits, and a live getJiraIssue<br/>read shows project BLUE?}
    LinkKey -- yes --> Bug[Create the Bug, naming only the keys that passed]
    LinkKey -- no --> SkipLink[Skip the key, reply Skipped n related items<br/>that failed the key check, no key text]
    SkipLink --> Bug
    Bug --> Link[Add the Relates links]
    Link --> Verify[Verify with linkedIssues, set the row's ticket, reply with the key]
    Owner -- skip --> Skip[Set only the row's skipped column to yes,<br/>keep its verdict and state]
```

- The marker line is `blue-sre-alert: <rule uid> <instance> <YYYY-MM-DD>`, with an optional ` changed`. A marker counts only when its comment's author and `updateAuthor` are the agents' account. The 24 hours run from the comment's `created` time.
- Reply format: the label before the colon in a Slack reply is bold (`*Cause*: text`), and every ticket key, also in the Thinking block, is a link as `steering/ticket-links.md` says. The investigator writes plain `<Label>: <text>` bullets and plain keys, and the orchestrator adds the bold and builds each link itself, only for a key that matches `^BLUE-[0-9]+$` and passed the link key check (a live Jira result shows project `BLUE`). Nothing in a Jira comment is bold.
- Silence suggestion: a `known=<KEY>` reply for an open ticket whose `sprint:` line says active or future ends with the line `*Suggestion*: silence this alert until after the next release goes out.` It is a suggestion only. No agent creates a silence, and the user creates it in Grafana.
- The owner can close any Slack thread, an alert thread too, with `.done` (see "Close a Slack Thread (`.done`)" in `agents/prompts/blue-kc-orchestrator.md`). A closed thread gets no reply until a message tags the bot, except the `Resolved at <time>` reply of step 2, which doesn't reopen it.
- A reply in an alert thread goes only to step 8 and never reaches steps 1 to 7. So the owner's `create` can't hit the repeat path, and a shared user's reply posts nothing and writes nothing.
- Step 4 adds ONE Alerts row for each investigation when the report returns: `ts`, rule uid, instance, env, `state` `firing`, `thread`, and the report's verdict. Steps 6 to 8 update that row and never add another. So a new issue or a regression counts for the repeat check and the hourly limit like a known bug, RESOLVED finds its row, and the owner's `create` and `skip` find it by thread. Steps 6 and 7 change the `verdict` only when a key check turns the reported verdict into `new` or `regression-of=<KEY>`.
- The alerts ledger table has `state` (`firing` or `resolved`) and a `skipped` column apart from `verdict`. RESOLVED and `skip` change only those two, so the investigation still counts for the repeat check and the hourly limit. The repeat check counts only the verdicts `known=<KEY>`, `new`, and `regression-of=<KEY>`. The hourly limit counts those and `failed`. A `repeat`, `limited`, or `ignored` row is counted by neither. RESOLVED posts `Resolved at <time>` in the thread of the newest investigated row, a `failed` row included and a `repeat` or `limited` row never, and sets `state` to `resolved` on every `firing` row for that rule uid and instance.
- A failed investigation (`ALERT_INVESTIGATION_FAILED`, a failed `spawn_run`, or a discarded report) adds the one row with the verdict `failed` and posts one line in the thread: `Investigation failed.`, the owner tag, and a note that the next fire of the same rule and instance is investigated again, with no reason text from the report. The `failed` row counts toward the hourly limit, so retries can't storm, but it never starts or extends the repeat window. So a real alert is not left untriaged for `slack_repeat_hours`, and the owner knows about it.
- A failed `artifact_list` or `artifact_get` never creates a ledger and never counts as none: the run stops and posts nothing. Only a successful `artifact_list` with no exact title match creates the ledger.
- The key in a `known=<KEY>` or `regression-of=<KEY>` verdict comes from an untrusted report. It must match `^BLUE-[0-9]+$` and `getJiraIssue` must show project `BLUE` (and an open status for `known=`) before any comment or link. Otherwise the alert takes the new issue path with no comment on that key, and the key stays out of the thread text.
- The related keys come from the same untrusted report. A findings post (step 7) leaves out a `Related` key that fails the link key check (the pattern, and a live Jira result that shows project `BLUE`). In the `create` flow (step 8), the Bug description and a `Relates` link use a key only when it also appears in the findings post the owner saw in the thread, matches `^BLUE-[0-9]+$`, and shows project `BLUE` on a live `getJiraIssue` read. Any other key is skipped, and the thread reply adds `Skipped <n> related item(s) that failed the key check.` with the count and no key text. The `regression-of=<KEY>` ticket is linked after the key check of step 7. The links are verified with `issue in linkedIssues(<KEY>)`.
- The Jira comment dedupe fails closed. When `listJiraIssueComments` fails, or the pages run out without `isLast: true`, or the agents' account ID is unknown, no comment is posted and the reply is `Could not check <KEY>'s comments, no Jira comment posted.` A ledger hit with no live marker still counts as noted, so only the `changed` path can comment then, under its own rules. The investigator reads the newest marked comment of the ticket itself to compare the error classes and the peak count.
- In step 8, a thread with no ledger row (a RESOLVED-only thread has none) gets nothing. `create` is accepted only on a row with the verdict `new` or `regression-of=<KEY>`. When that row's `ticket` is already set, the reply is `*Already tracked*: <KEY>` before any Jira search, and the Jira search for an open ticket is the second guard.
- A rule title longer than 120 characters, or with a backtick, a line break, `@`, `<`, or `](`, is shown as `<alert rule name withheld>`. The rule uid and the instance still identify the alert.
- A ticket gets at most two comments for a rule uid and instance in 24 hours: one occurrence comment and one `changed` comment.
- Jira comments need no approval. Creating a ticket needs the owner's `create` reply, from the owner's user ID, in the alert thread.
- AWS is not part of this version: the read-only AWS server has no command tool, so queue and CloudWatch metrics come through Grafana. New Relic is a planned follow-up PR.
