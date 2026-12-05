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
```

| Agent | Job | Writes? |
| -- | -- | -- |
| `blue-kc-planner` | Questions and the plan | No |
| `blue-kc-dev` | Implement, run pre-commit, commit, fix or dismiss CodeRabbit threads | Yes, never pushes or replies |
| `blue-kc-reviewer` | Check the diff against the request | No |
| `blue-kc-security` | Security review with scanners | No |
| `blue-kc-test` | Run tests and coverage | No |
| `blue-kc-publisher` | Push, open the PR, Jira post-PR steps, reply on CodeRabbit threads | Pushes only |
| `blue-kc-ci-reviewer` | Read GitHub, Jenkins, and Codecov results, list open CodeRabbit threads | No |
| `blue-kc-flaky-triage` | Weekly flaky test report and ticket drafts, one ticket per application. Started by `blue-kc-orchestrator` on the weekly cron or on request | No |
| `blue-kc-renovate-triage` | Stale Renovate PR report and ticket drafts, one ticket per root cause. Started by `blue-kc-orchestrator` on request | No |
| `blue-kc-release-review` | Pre- and post-release review research, drafts, and proposals. Started by `blue-kc-orchestrator` on the review crons or on request | Drafts, manifest, and inventory under `/tmp/BLUE-*/` only, never the git worktrees, clones, or `.git` paths there |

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
    Both --> Ok([Go to Test])
    Rev --> Ok
```

A `NEEDS_CHANGES` or `SECURITY_FINDINGS` verdict sends the work back to `blue-kc-dev` (see [Fix loops](#7-fix-loops)).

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
    Follow -- no --> Final[Final report to the user]
    Final --> StopWatch["monitor_stop, if a watch is armed"]
    StopWatch --> Done([Done])
    Follow -- yes --> Keep["Keep the watch. After the push or update, run stage 7 again"]
    Keep --> CI
    CI -- CI_PENDING --> Report[Report CI_PENDING to the user]
    Report --> Inspect{"monitor_inspect:<br/>watch on this PR?"}
    Inspect -- "armed on another PR" --> Stop([Report why and stop])
    Inspect -- "armed on this PR" --> Wait["Keep it, don't call monitor_watch"]
    Inspect -- "already ended on this PR<br/>in this chat" --> Stand([No new watch. CI_PENDING report stands])
    Inspect -- "never armed on this PR<br/>in this chat" --> Arm{monitor_watch<br/>available?}
    Arm -- no --> Stop
    Arm -- yes --> Watch["Watch: probe every 5 minutes, at most 6 wakes, 2 hour cap"]
    Wait --> Watch
    Watch -- wake --> Guard{"Any stage run in progress?<br/>Fix round, review, test run,<br/>publisher, or blue-kc-ci-reviewer"}
    Guard -- yes --> News["Report the news to the user, start nothing else"]
    News --> Watch
    Guard -- no --> CI
    Watch -- "6 wakes, 2 hour cap,<br/>or user says stop" --> Stand
    CI -- "CI_FAIL (also for an open CodeRabbit thread)" --> Dev(["Keep the watch. Back to blue-kc-dev"])
```

On `CI_PENDING`, `blue-kc-orchestrator` first reports to the user, then calls `monitor_inspect` (see [CI Watcher](../agents/prompts/blue-kc-pipeline.md#ci-watcher)). With a watch armed on this PR, it keeps that watch, doesn't call `monitor_watch`, and goes back to waiting. With a watch on this PR that already ended in this chat (6 wakes used, the 2 hour cap, or stopped), it arms no other: the `CI_PENDING` report stands and it stops. An ended monitor can still show in `monitor_inspect`. If it shows no monitor at all, the PR counts as never armed, unless `blue-kc-orchestrator` armed a watch on it earlier in this chat. Only a PR that has never had a watch in this chat gets one, once, with `monitor_watch`. This holds for every later `CI_PENDING`, including the stage 7 run after a `CI_FAIL` fix push or a branch update. If the tool is missing or refused, or a monitor is already armed on another PR, it reports and stops.

Probes cost no model turn, and only wakes do. Each wake runs `blue-kc-ci-reviewer` on the PR's current `head.sha`, read from GitHub, and a check on an older commit counts as pending. While a fix round, a review, a test run, a publisher run, or a `blue-kc-ci-reviewer` run is in progress, a wake only reports its news to the user and starts nothing else. That prevents a second `blue-kc-ci-reviewer` run, which could return a second `CI_FAIL`, start a second `blue-kc-dev` run on the same branch, and count two fix rounds. The watch stays across fix pushes and branch updates. It is revised with `monitor_update` only when its wake instructions or limits change, never on every push, and never stopped and started again. On `CI_FAIL` it keeps the watch and takes the normal fix path from the orchestrator's turn, because `monitor_stop` from a woken turn may leave nothing watching the fix push. The watch ends on `CI_PASS` with no further push or branch update, after 6 wakes, at the 2 hour cap, or when the user says stop, and an ended watch is not re-armed. `monitor_stop` is called only after the final report. Whether checks that finish red wake the session is unverified. A wake is not a fix round. The behind-count check and any second branch update wait until the watch has delivered a verdict other than `CI_PENDING`, or has ended.

An OPEN CodeRabbit review thread gives `CI_FAIL` even when every check is green. What makes a thread OPEN, including one reopened by (b), is in [steering/coderabbit.md](../steering/coderabbit.md#find-the-threads) (see also [CodeRabbit loop](#7a-coderabbit-loop)).

## 7. Fix loops

Almost every problem goes back to `blue-kc-dev`. Each fix reruns the security gate and the test gate. The limits are in [Loop Limits](../agents/prompts/blue-kc-pipeline.md#loop-limits).

| Stage | Verdict | Goes to |
| -- | -- | -- |
| `blue-kc-reviewer` | `NEEDS_CHANGES` | `blue-kc-dev` |
| `blue-kc-security` | `SECURITY_FINDINGS` | `blue-kc-dev` |
| `blue-kc-test` | `TESTS_FAIL` | `blue-kc-dev` |
| `blue-kc-publisher` | `BLOCKED`: file overlap, conflict, or signing error | `blue-kc-dev` (signing error: ask the user) |
| `blue-kc-publisher` | `BLOCKED`: anything else | Ask the user |
| `blue-kc-dev` | `BLOCKED` | Ask the user |
| `blue-kc-ci-reviewer` | `CI_FAIL` (also for an open CodeRabbit thread) | `blue-kc-dev` (the watch stays armed) |
| `blue-kc-ci-reviewer` | `CI_PENDING` | Report, then arm the CI watch only if this PR never had one in this chat (6 wakes, 2 hour cap). An armed or ended watch gets no new one |

On an unpublished branch, `blue-kc-dev` may rebase or amend. On a published branch it adds new commits.

```mermaid
flowchart LR
    Finding[Finding or failure] --> Dev[blue-kc-dev fixes]
    Dev --> Gates[Security and test gates rerun]
    Gates --> Stages[Review, test, publish again<br/>user approves CodeRabbit dismissals first]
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
