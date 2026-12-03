# Blue KiroCrew Pipeline

The pipeline that `blue-kc` runs for planned work. `blue-kc` is the only agent that delegates. The stage agents never spawn anything.

## Rules

- Run every stage with `spawn_run`, one stage per call, using `agent: <stage agent>` and `cwd: <repo path>`. Each run starts in its own process with that agent's own MCP servers, shell limits, and hooks.
- Never use `invoke_sub_agent` or `spawn_sub_agents`. They share this chat's MCP servers and limits, so KiroCrew refuses them.
- `spawn_run` accepts `cwd` only under KiroCrew's allowed roots (`~/workspace`, `~/workspaces`, `~/workplace`, `~/workplaces`). When the repo is elsewhere, omit `cwd` and name the repo's absolute path in the task.
- For a hard implementation job, pass `model: claude-opus-5.5` in that `spawn_run` call to `blue-kc-dev`.
- `spawn_run` returns before the stage finishes. Wait for each run's completion event and read its final verdict line before you start the next stage.
- Start implementation only after the user explicitly approves the plan.

## Stages

1. `blue-kc-planner`: investigate the work and return either clarifying questions or an implementation plan.
2. `blue-kc`: relay the planner's questions or plan to the user. Send the answers back to `blue-kc-planner` until it returns a plan, then get the user's explicit approval.
3. `blue-kc-dev`: implement the approved plan on the ticket branch and commit. Don't push or open a PR yet.
4. `blue-kc-reviewer` and `blue-kc-security`, as two parallel runs. Wait for both.
5. `blue-kc-test`.
6. `blue-kc-dev`: push and open a full PR, then do the Jira post-PR steps. Open a draft PR only if the user asked for a draft.
7. `blue-kc-ci-reviewer`. Skip this stage for draft PRs.

## Verdicts

| Stage | Verdict | Next step |
| -- | -- | -- |
| `blue-kc-planner` | `QUESTIONS` | Relay the questions to the user, then run `blue-kc-planner` again with the answers |
| `blue-kc-planner` | `PLAN_READY` | Show the plan to the user and wait for approval |
| `blue-kc-dev` | `IMPLEMENTED` | Continue to the next stage |
| `blue-kc-dev` | `BLOCKED` | Report the reason and ask the user how to proceed |
| `blue-kc-reviewer` | `APPROVED` | Continue once `blue-kc-security` also passes |
| `blue-kc-reviewer` | `NEEDS_CHANGES` | Back to stage 3 with the findings |
| `blue-kc-security` | `SECURITY_PASS` | Continue once `blue-kc-reviewer` also approves |
| `blue-kc-security` | `SECURITY_FINDINGS` | Back to stage 3 with the findings |
| `blue-kc-test` | `TESTS_PASS` | Continue to stage 6 |
| `blue-kc-test` | `TESTS_FAIL` | Back to stage 3 with the failures |
| `blue-kc-ci-reviewer` | `CI_PASS` | Report done |
| `blue-kc-ci-reviewer` | `CI_PENDING` | Report and stop |
| `blue-kc-ci-reviewer` | `CI_FAIL` | Back to stage 3, then stages 4 and 5, push to the same PR, then stage 7 |

## Fix Loops

Fix loops stop after 3 rounds. Then report the open findings and ask the user how to proceed.

## Stage Prompts

`spawn_run` sessions don't keep context, so every stage prompt must include:

- the full plan, or for `blue-kc-planner` the original request and any answers so far
- the ticket key
- the repo's absolute path
- the branch name
- the latest findings
- the PR number, if one exists

Give `blue-kc-reviewer` the original request as well as the plan, so it can check for anything missed.

Split large plans into several `blue-kc-dev` calls, and check `git log` after each one.
