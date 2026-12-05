# Git Branches

## Scope

- Agent prompts can narrow these rules.
- Read-only and review agents (`blue-kc-planner`, `blue-kc-reviewer`, `blue-kc-security`, `blue-kc-test`, `blue-kc-ci-reviewer`) report the behind count and never rebase.
- `blue-kc-publisher` follows the rebase rules in its own prompt: it rebases only before the first push, and only when no changed file overlaps with `origin/main`. For a published branch it calls `update_pull_request_branch` only after its push, when `blue-kc-orchestrator`'s prompt asks for it.

## Start From main

- Run `git fetch origin` before any work in a repo.
- Create every new branch from `origin/main`: `git switch -c <TICKET>-short-description origin/main`. Don't branch from a local `main` (it can be stale) or from another feature branch.
- Use another base only when the user names one, or the repo has no `main`.

## Stay Up to Date

- Before any work on an existing branch, run `git fetch origin`, then `git rev-list --left-right --count origin/main...HEAD`. The first number is how many commits `main` has that the branch lacks.
- Unpublished branch behind `main`: `blue-kc-dev` (the agent that does the work) rebases it with `git rebase -S origin/main`. If it conflicts, run `git rebase --abort` and report the files. `blue-kc-dev` may also amend an unpublished branch.
- Published branch (the branch exists on the remote): don't leave it behind `main`. Fix rounds add new commits. Don't rebase, amend, or force-push it unless the user approves a force-push. If the user approves, `blue-kc-dev` rebases it locally and the user runs the force-push. Otherwise `blue-kc-orchestrator` has `blue-kc-publisher` update it with GitHub's update-branch merge, after its push, which adds a merge commit to the remote branch only. That merge commit is accepted because a rebase would need a force-push. `blue-kc-dev` and the other agents never update the branch themselves: they report the behind count and the files that both the branch and `main` changed.
- Keep the history linear. A merge commit is acceptable only when it is the simplest solution, such as the branch update above. Don't create one yourself: no `git pull`, and no `git merge` without `--ff-only`. A fast-forward is not a merge commit.
- Agents never force-push. If a push is refused as non-fast-forward, report `BLOCKED` and ask the user.
- When you report on a branch or PR, say how far behind `main` it is.
