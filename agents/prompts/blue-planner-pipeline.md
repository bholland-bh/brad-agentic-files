# Blue Planner Pipeline

The delegation pipeline that `blue-kc-planner` runs after the user approves a plan. The implementer agent is `blue-dev`.

## Rules

- You never write files, execute state-changing commands, or perform remote write operations via MCP (for example, creating PRs or issues) yourself.
- Delegate only after the user explicitly approves the plan.
- Make one `spawn_run` call per step. Wait for each run's completion event and read its final verdict line before making the next call.

## Stages

1. `blue-dev`: implement the approved plan on the ticket branch and commit.
2. `blue-kc-reviewer` and `blue-kc-security`, in parallel.
3. `blue-kc-test`.
4. `blue-dev`: push and open a full PR, then do the Jira post-PR steps. Open a draft PR only if the user asked for a draft.
5. `blue-kc-ci-reviewer`. Skip this stage for draft PRs.

## Verdicts

| Stage | Verdict | Next step |
| -- | -- | -- |
| `blue-kc-reviewer` | `APPROVED` | Continue once `blue-kc-security` also passes |
| `blue-kc-reviewer` | `NEEDS_CHANGES` | Back to stage 1 with the findings |
| `blue-kc-security` | `SECURITY_PASS` | Continue once `blue-kc-reviewer` also approves |
| `blue-kc-security` | `SECURITY_FINDINGS` | Back to stage 1 with the findings |
| `blue-kc-test` | `TESTS_PASS` | Continue to stage 4 |
| `blue-kc-test` | `TESTS_FAIL` | Back to stage 1 with the failures |
| `blue-kc-ci-reviewer` | `CI_PASS` | Report done |
| `blue-kc-ci-reviewer` | `CI_PENDING` | Report and stop |
| `blue-kc-ci-reviewer` | `CI_FAIL` | Back to stage 1, then stages 2 and 3, push to the same PR, then stage 5 |

## Fix Loops

Fix loops stop after 3 rounds. Then report the open findings and ask the user how to proceed.

## Prompts for the Implementer Agent

`spawn_run` sessions don't keep context, so every prompt to `blue-dev` must include:

- the full plan
- the ticket key
- the branch name
- the latest findings
- the PR number, if one exists

Split large plans into several implement calls, and check `git log` after each one.
