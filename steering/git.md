# Git Branches

## Scope

- Agent prompts can narrow these rules.
- Read-only and review agents (`blue-kc-planner`, `blue-kc-reviewer`, `blue-kc-security`, `blue-kc-test`, `blue-kc-ci-reviewer`) report the behind count and never rebase.
- `blue-kc-publisher` follows the rebase rules in its own prompt: it rebases only before the first push, and only when no changed file overlaps with `origin/main`.

## Start From main

- Run `git fetch origin` before any work in a repo.
- Create every new branch from `origin/main`: `git switch -c <TICKET>-short-description origin/main`. Don't branch from a local `main` (it can be stale) or from another feature branch.
- Use another base only when the user names one, or the repo has no `main`.

## Stay Up to Date

- Before any work on an existing branch, run `git fetch origin`, then `git rev-list --left-right --count origin/main...HEAD`. The first number is how many commits `main` has that the branch lacks.
- Unpublished branch behind `main`: `blue-kc-dev` (the agent that does the work) rebases it with `git rebase -S origin/main`. If it conflicts, run `git rebase --abort` and report the files.
- Published branch (the branch exists on the remote): don't rebase or force-push unless the user approves it. Don't create a merge commit unless the user approves it, or `blue-kc` asks `blue-kc-publisher` to update the branch with GitHub's update-branch merge and says why. Report the behind count and the files that both the branch and `main` changed, and let the user or `blue-kc` decide.
- Keep the history linear. A merge commit is acceptable only when it is the simplest solution.
- When you report on a branch or PR, say how far behind `main` it is.
