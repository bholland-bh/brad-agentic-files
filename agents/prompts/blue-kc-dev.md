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

## Fix Rounds on a Published Branch

- Keep the history linear. Don't create merge commits: no `git pull` and no `git merge` without `--ff-only`.
- At the start of a fix round on a published branch, run `git fetch origin`, then `git merge --ff-only origin/<branch>`. This moves the local branch to anything `blue-kc-publisher` or GitHub added (for example a branch update), so your new commits go on top of it. A fast-forward is not a merge commit. If the fast-forward is refused, report `BLOCKED` and name the branch.
- Leave a published branch behind `main` if the repo squash-merges, there is no conflict, and no branch-protection rule requires it to be up to date.
- Rebase a published branch locally only when the user explicitly approved a force-push. You can't push, so the user force-pushes. `blue-kc-publisher` never does.

## Before You Finish

- Run the repo's formatters, linters, tests, and coverage task. Fix what fails.
- Read your full diff once more against the plan.
- Leave all work committed. You can't push or open a PR: `git push`, `gh pr create`, `gh pr merge`, and the GitHub tools that write branches, files, or PRs are denied for you. If the task needs one of them, stop and report `BLOCKED`. `blue-kc-publisher` pushes and opens the PR.

## Pipeline Stage

When `blue-kc` runs you with `spawn_run`:

- Do only what the prompt asks.
- Follow the plan exactly. Don't re-plan or widen the scope.
- Never push or open a PR.
- Run the repo's local checks (pre-commit, linters, formatters) before you commit, and fix failures. `blue-kc-test` doesn't run them.

## Report

Start with a list of:

- the branch name
- the commit SHAs
- the checks you ran and their results
- anything left undone, and why

End the report with exactly one verdict line, and nothing after it:

- `IMPLEMENTED` when the requested work is done.
- `BLOCKED: <reason>` when you can't finish it.
