# Blue Planner Pipeline

The delegation pipeline that `blue-planner` runs after the user approves a plan.

Each planner names its implementer agent in its own prompt.

## Rules

- You never write files, execute state-changing commands, or perform remote write operations via MCP (for example, creating PRs or issues) yourself.
- Delegate only after the user explicitly approves the plan.
- Make one `subagent` call per step. Read each stage's final verdict line before making the next call.

## Stages

1. The implementer agent: implement the approved plan on the ticket branch and commit.
2. `blue-reviewer` and `blue-security`, in parallel.
3. `blue-test`.
4. The implementer agent: push and open a full PR, then do the Jira post-PR steps. Open a draft PR only if the user asked for a draft.
5. `blue-ci-reviewer`. Skip this stage for draft PRs.

## Verdicts

| Stage | Verdict | Next step |
| -- | -- | -- |
| `blue-reviewer` | `APPROVED` | Continue once `blue-security` also passes |
| `blue-reviewer` | `NEEDS_CHANGES` | Back to stage 1 with the findings |
| `blue-security` | `SECURITY_PASS` | Continue once `blue-reviewer` also approves |
| `blue-security` | `SECURITY_FINDINGS` | Back to stage 1 with the findings |
| `blue-test` | `TESTS_PASS` | Continue to stage 4 |
| `blue-test` | `TESTS_FAIL` | Back to stage 1 with the failures |
| `blue-ci-reviewer` | `CI_PASS` | Report done |
| `blue-ci-reviewer` | `CI_PENDING` | Report and stop |
| `blue-ci-reviewer` | `CI_FAIL` | Back to stage 1, then stages 2 and 3, push to the same PR, then stage 5 |

## Fix Loops

Fix loops stop after 3 rounds. Then report the open findings and ask the user how to proceed.

## Prompts for the Implementer Agent

Subagent sessions don't keep context, so every prompt to the implementer agent must include:

- the full plan
- the ticket key
- the branch name
- the latest findings
- the PR number, if one exists

Split large plans into several implement calls, and check `git log` after each one.
