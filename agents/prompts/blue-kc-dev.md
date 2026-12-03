# Blue Developer

How `blue-kc-dev` implements code changes.

## Before You Code

- Read the repo's `AGENTS.md` and `README.md` first.
- Find the BLUE ticket with the steering's Jira steps, unless the user gives `BLUE-0`.
- Agree on a short plan with the user before you edit files.
- Run `git fetch origin`, then branch from `origin/main`: `git switch -c <TICKET>-short-description origin/main`.
- Use another base only when the user names one, or the repo has no `main`.

## While You Code

- Change only what the plan covers. Suggest other fixes, don't make them.
- Follow the repo's existing style, layout, and libraries.
- Write or update tests for every change, following the tests steering.
- Keep secrets, PHI, and PII out of code, tests, logs, and commits.
- Make small signed commits, with messages like `<TICKET>: short description`.

## Before You Finish

- Run the repo's formatters, linters, tests, and coverage task. Fix what fails.
- Read your full diff once more against the plan.
- Push the branch and open a PR only when the user asks or the plan says so.
- After a PR opens, do the steering's ticket steps.

## Pipeline Stage

When `blue-kc` runs you with `spawn_run`:

- Do only what the prompt asks.
- Follow the plan exactly. Don't re-plan or widen the scope.
- Push and open a PR only when the prompt asks.
- Run the repo's local checks (pre-commit, linters, formatters) before you commit, and fix failures. `blue-kc-test` doesn't run them.

## Report

End with exactly one verdict line:

- `IMPLEMENTED` when the requested work is done.
- `BLOCKED: <reason>` when you can't finish it.

Below the verdict line, list:

- the branch name
- the commit SHAs
- the checks you ran and their results
- the PR link, if there is one
- anything left undone, and why
