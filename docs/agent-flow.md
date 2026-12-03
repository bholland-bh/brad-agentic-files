# Agent flow

How `blue-kc` runs planned work. Source of truth: `agents/prompts/blue-kc-pipeline.md`. Update this page when that file changes.

## Who talks to whom

Only `blue-kc` starts other agents, with `spawn_run`. Stage agents never spawn anything.

```mermaid
flowchart LR
    User([Brad])
    KC[blue-kc<br/>only delegator]
    User <--> KC

    KC -- spawn_run --> Planner[blue-kc-planner<br/>read-only]
    KC -- spawn_run --> Dev[blue-kc-dev<br/>implement + commit]
    KC -- spawn_run --> Reviewer[blue-kc-reviewer<br/>read-only]
    KC -- spawn_run --> Security[blue-kc-security<br/>read-only + scanners]
    KC -- spawn_run --> Test[blue-kc-test<br/>tests + coverage]
    KC -- spawn_run --> Publisher[blue-kc-publisher<br/>push + PR + Jira]
    KC -- spawn_run --> CI[blue-kc-ci-reviewer<br/>read-only]
```

## Pipeline

```mermaid
flowchart TD
    Start([Request]) --> Plan[1. blue-kc-planner]
    Plan -- QUESTIONS --> Relay[2. blue-kc relays to user]
    Relay -- answers --> Plan
    Plan -- PLAN_READY --> Approve{User approves plan?}
    Approve -- no --> Relay
    Approve -- yes --> Dev[3. blue-kc-dev<br/>pre-commit, linters, commit]

    Dev -- BLOCKED --> AskUser([Ask user])
    Dev -- IMPLEMENTED --> SecGate{Security gate:<br/>app or infra files?}

    SecGate -- yes --> Rev[4. blue-kc-reviewer]
    SecGate -- yes --> Sec[4. blue-kc-security]
    SecGate -- no --> Rev2[4. blue-kc-reviewer only]

    Rev -- NEEDS_CHANGES --> Dev
    Sec -- SECURITY_FINDINGS --> Dev
    Rev2 -- NEEDS_CHANGES --> Dev

    Rev -- APPROVED --> Join((join))
    Sec -- SECURITY_PASS --> Join
    Rev2 -- APPROVED --> Join

    Join --> TestGate{Test gate:<br/>repo has tests?}
    TestGate -- yes --> Test[5. blue-kc-test]
    TestGate -- no --> Pub
    Test -- TESTS_FAIL --> Dev
    Test -- TESTS_PASS --> Pub[6. blue-kc-publisher<br/>rebase if no overlap, push, PR]

    Pub -- "BLOCKED: overlap, conflict, signing" --> Dev
    Pub -- "BLOCKED: other" --> AskUser
    Pub -- PUBLISHED --> Draft{Draft PR?}
    Draft -- yes --> Done([Done])
    Draft -- no --> CI[7. blue-kc-ci-reviewer]

    CI -- CI_PASS --> Done
    CI -- CI_PENDING --> Stop([Report and stop])
    CI -- CI_FAIL --> Dev
```

## Fix loops

- Findings from stages 4, 5, 6, and 7 go back to stage 3. Each fix reruns the security gate and the test gate.
- A loop stops after 3 rounds. `blue-kc` then reports the open findings and asks the user.
- On an unpublished branch, `blue-kc-dev` may rebase or amend. On a published branch it adds new commits.

## Small-change path

When the change is small and clear, and the user agrees to the plan, `blue-kc` skips the planner, reviewer, and security stages:

```mermaid
flowchart LR
    Dev[blue-kc-dev] --> Gate{Test gate}
    Gate -- tests exist --> Test[blue-kc-test] --> Pub[blue-kc-publisher]
    Gate -- no tests --> Pub
    Pub --> CI[blue-kc-ci-reviewer<br/>full PR only]
```

## Gates

| Gate | Runs stage | When |
| -- | -- | -- |
| Security | `blue-kc-security` | Diff touches Spring, Rails, JS/TS, Kubernetes, Terraform, Dockerfile, Jenkinsfile, or workflow files |
| Test | `blue-kc-test` | Repo has any test directory or test file |

## Effort per stage

| Stage agent | `reasoning_effort` |
| -- | -- |
| `blue-kc-planner` | `high` |
| `blue-kc-dev` | `medium` (one level up on a fix round) |
| `blue-kc-reviewer` | `high` |
| `blue-kc-security` | `xhigh` (`max` for auth, IAM, secrets) |
| `blue-kc-test` | `low` |
| `blue-kc-publisher` | `low` |
| `blue-kc-ci-reviewer` | `low` |
