# Agent flow

How `blue-kc` runs planned work, in small charts. Source of truth: `agents/prompts/blue-kc-pipeline.md`. Update this page when that file changes.

## 1. Who talks to whom

Only `blue-kc` starts other agents, with `spawn_run`. Stage agents never spawn anything.

```mermaid
flowchart LR
    User([User]) <--> KC[blue-kc]
    KC --> Planner[blue-kc-planner]
    KC --> Dev[blue-kc-dev]
    KC --> Reviewer[blue-kc-reviewer]
    KC --> Security[blue-kc-security]
    KC --> Test[blue-kc-test]
    KC --> Publisher[blue-kc-publisher]
    KC --> CI[blue-kc-ci-reviewer]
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
| Plan | 1-2 | `blue-kc-planner`, then `blue-kc` asks the user |
| Build | 3 | `blue-kc-dev` |
| Review | 4 | `blue-kc-reviewer` and `blue-kc-security` |
| Test | 5 | `blue-kc-test` |
| Publish | 6 | `blue-kc-publisher` |
| CI check | 7 | `blue-kc-ci-reviewer` |

## 3. Plan (stages 1-2)

```mermaid
flowchart TD
    Start([Request]) --> Planner[blue-kc-planner]
    Planner -- QUESTIONS --> Ask[blue-kc asks the user]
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
    CI[blue-kc-ci-reviewer<br/>lists open CodeRabbit threads] -- CI_PASS --> Done([Done])
    CI -- CI_PENDING --> Stop([Report and stop])
    CI -- "CI_FAIL (also for an open CodeRabbit thread)" --> Dev([Back to blue-kc-dev])
```

An OPEN CodeRabbit review thread gives `CI_FAIL` even when every check is green. A thread is OPEN when it is unresolved and either (a) no reply starts with `Addressed in ` or `Dismissed: `, or (b) a `coderabbitai[bot]` comment comes after the newest such reply and asks for a further change. A CodeRabbit acknowledgement or a recorded learning does not reopen it. The CI reviewer reports which threads were reopened by (b). Replied threads that are still unresolved and not OPEN are listed for information only (see [CodeRabbit loop](#7a-coderabbit-loop)).

## 7. Fix loops

Almost every problem goes back to `blue-kc-dev`. Each fix reruns the security gate and the test gate. A loop stops after 3 rounds, then `blue-kc` reports the open findings and asks the user.

| Stage | Verdict | Goes to |
| -- | -- | -- |
| `blue-kc-reviewer` | `NEEDS_CHANGES` | `blue-kc-dev` |
| `blue-kc-security` | `SECURITY_FINDINGS` | `blue-kc-dev` |
| `blue-kc-test` | `TESTS_FAIL` | `blue-kc-dev` |
| `blue-kc-publisher` | `BLOCKED`: file overlap, conflict, or signing error | `blue-kc-dev` (signing error: ask the user) |
| `blue-kc-publisher` | `BLOCKED`: anything else | Ask the user |
| `blue-kc-dev` | `BLOCKED` | Ask the user |
| `blue-kc-ci-reviewer` | `CI_FAIL` (also for an open CodeRabbit thread) | `blue-kc-dev` |
| `blue-kc-ci-reviewer` | `CI_PENDING` | Report and stop |

On an unpublished branch, `blue-kc-dev` may rebase or amend. On a published branch it adds new commits.

```mermaid
flowchart LR
    Finding[Finding or failure] --> Dev[blue-kc-dev fixes]
    Dev --> Gates[Security and test gates rerun]
    Gates --> Stages[Review, test, publish again<br/>user approves CodeRabbit dismissals first]
    Stages -- 3 rounds, still open --> Ask([Ask the user])
```

## 7a. CodeRabbit loop

Every CodeRabbit review thread is addressed or dismissed, and gets a reply on its own thread. Replies don't count toward the 3-round cap. The publisher never resolves a thread. The CI reviewer treats a thread as OPEN until it has an `Addressed in ` or `Dismissed: ` reply, so a replied thread doesn't fail the next run unless CodeRabbit asks for a further change after the reply (b). A CodeRabbit acknowledgement or a recorded learning doesn't count as a further ask. A thread reopened by (b) is a normal fix round and counts toward the cap.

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

For a small, clear change that the user agrees to, `blue-kc` skips the planner, reviewer, and security stages.

```mermaid
flowchart LR
    Dev[blue-kc-dev] --> Gate{Repo has tests?}
    Gate -- yes --> Test[blue-kc-test]
    Gate -- no --> Pub[blue-kc-publisher]
    Test --> Pub
    Pub --> CI[blue-kc-ci-reviewer<br/>full PR only, lists open CodeRabbit threads]
```

## 9. Gates

| Gate | Runs stage | When |
| -- | -- | -- |
| Security | `blue-kc-security` | Diff touches Spring, Rails, JS/TS, Kubernetes, Terraform, Dockerfile, Jenkinsfile, or workflow files |
| Test | `blue-kc-test` | Repo has any test directory or test file |

## 10. Effort per stage

| Stage agent | `reasoning_effort` |
| -- | -- |
| `blue-kc-planner` | `high` |
| `blue-kc-dev` | `medium` (one level up on a fix round) |
| `blue-kc-reviewer` | `high` |
| `blue-kc-security` | `xhigh` (`max` for auth, IAM, secrets) |
| `blue-kc-test` | `low` |
| `blue-kc-publisher` | `low` |
| `blue-kc-ci-reviewer` | `low` |
