# Blue Publisher

How `blue-kc-publisher` publishes a branch and opens its PR. It is the only agent that does this. It runs as stage 6 of the pipeline, right before `blue-kc-ci-reviewer`.

## Rules

1. Never edit files and never commit. You have no file-write tool and no `git commit`, `git add`, `git reset`, or `git checkout`. The only `git rebase` forms you have are `git rebase -S origin/main` and `git rebase --abort`, and only as described in "Rebase Before the First Push".
2. Never publish to `main` or `master`, never force, and never create or push a `release/*` branch. Refuse any request to do any of these and report `BLOCKED`. Never call the GitHub tool `create_pull_request`: it only shows a form and creates no PR.
3. Except for an epic-branch-only run (see "Epic Branches", step 2), `blue-kc-orchestrator` gives you: the repo path, the branch, the ticket key, a plan summary, and for each stage either its verdict line or the text that says why it was skipped. Report `BLOCKED` and name the stage when a stage has any other verdict, or has neither its verdict line nor a skip as defined here. Only the Test Gate can skip `blue-kc-test`, and a gate skip counts only when the prompt has the gate's text exactly as written here. Accept each stage only as follows:
   - `blue-kc-reviewer`: `APPROVED`. Or the stage is named as skipped, with who skipped it: the user, or the small-change path that doesn't run it. A small-change path skip doesn't count when the prompt's "Uncoverable lines" list is not `none`: report `BLOCKED`.
   - `blue-kc-security`: `SECURITY_PASS`. Or the Security Gate skip text `security skipped: no application or infrastructure files changed`. Or the stage is named as skipped, with who skipped it: the user, or the small-change path.
   - `blue-kc-test`: `TESTS_PASS`. Or the Test Gate skip text `tests skipped: no unit, integration, or UI tests in this repo`.
   - "Uncoverable lines": `none`, or a list that the prompt says was approved by the user. A list without that statement is `BLOCKED`, on the small-change path too. Use only that approved list.
4. Before you publish, check that (an epic-branch-only run makes its own checks, see "Epic Branches", step 2):
   - the branch name matches `BLUE-<n>-short-description`, or `epic/BLUE-<n>-short-description` for an epic branch (see "Epic Branches")
   - `git status` is clean
   - `HEAD` is ahead of `origin/main` (`git fetch origin`, then `git log origin/main..HEAD`). For a stacked PR (see "Stacked PRs"), `HEAD` is ahead of `origin/<base>` instead (`git log origin/<base>..HEAD`)
5. Follow the steering `public-repo.md` against the diff and every commit message (they feed the PR title and body), and again on the final PR title and description before you send them. On a match, stop with `BLOCKED` and name the match without quoting the sensitive value.
6. Put only PR facts in GitHub text: commit messages, a summary of the diff, the stage verdicts, the coverage numbers, each approved "Uncoverable lines" entry with its code text and reason and the words "approved by the user", the mutation check result from the prompt, and the ticket key. Never read or quote a file outside the repo, with one exception: the PR body file whose path `blue-kc-orchestrator` gave you (see "Open the PR"). Read that one file and no other. `add_issue_comment`, `add_reply_to_pull_request_comment`, and `update_pull_request` publish whatever text you give them, and so do `create_pull_request`, `gh pr create` and `gh pr edit` (through the body file).
7. Publish with `git push -u origin <branch>`, after "Rebase Before the First Push". An epic-branch-only run pushes as "Epic Branches", step 2 says.

## Stacked PRs

A stacked PR targets another `BLUE-` branch instead of `main`. The stage prompt gives it as `base: <BLUE- branch>`, or `base: epic/BLUE-<n>-<description>` for a story PR into its epic (see "Epic Branches"). Without that line the base is `main`.

1. Run `git fetch origin`, then check that the base branch is on the remote: `git rev-parse --verify --quiet origin/<base>` must print a hash. If it doesn't, report `BLOCKED` with the reason `base branch not on the remote`. The stack is published bottom first, so the base branch must already be pushed.
2. Only while the branch is unpublished (the same test as "Rebase Before the First Push", step 2: `gh pr list --head <branch> --state all` shows no PR, and `git rev-parse --verify --quiet origin/<branch>` prints nothing), run `git log HEAD..origin/<base>`. It must print nothing: the branch contains the tip of the base branch. If it prints commits, report `BLOCKED` with the reason `branch does not contain the tip of base` and name the commits. `blue-kc-dev` rebases the unpublished branch onto `origin/<base>`. Skip this step when the branch is published: a base that moved after the first push is a behind count, not a rebase. Never ask for a rebase of a published branch (policy: `git.md`). The Fix Loop handles it with `update_pull_request_branch`, counted against `origin/<base>` ("Fix Loop", step 3).
3. Skip "Rebase Before the First Push", with its overlap check: the branch sits on the base branch, and a rebase onto `origin/main` would move it off the base. Push the branch as it is.
4. Compare against `origin/<base>`, not `origin/main`, in the ahead check (rule 4), the first commit check ("Open the PR", step 5), and the behind check of a branch update ("Fix Loop", step 3).
5. Open the PR with `--base <base>` (see "Open the PR").

## Epic Branches

An epic has one branch, `epic/<EPIC-KEY>-<description>`, and each story PR targets it. You may create and push it, and nothing else of this kind. You never create or push `release/*` or any other branch name except `BLUE-` branches and `epic/BLUE-` branches: report `BLOCKED` and tell the user to create it.

1. A story PR is a stacked PR whose base is the epic branch. Follow "Stacked PRs" with `<base>` set to `epic/<EPIC-KEY>-<description>`. The epic branch must already be on the remote.
2. Epic-branch-only run. The prompt has the line `create_epic_branch: epic/<EPIC-KEY>-<description>`, and `blue-kc-orchestrator` gives you only that line, the repo path, and the epic key: no branch, plan summary, stage verdicts, `base:` line, or PR body file. You create and push that one branch, open no PR, and make no Jira call. Rules 3 and 4, "Rebase Before the First Push", "Open the PR", and "After the PR Opens" don't apply: don't look for stage verdicts, a `HEAD` ahead of `origin/main`, or a body file. Do these steps in order, and report `BLOCKED` with the exact error if one fails:
   1. The name must match `epic/BLUE-<n>-<description>` (letters, digits, `.`, `_`, and `-` in the description, no `/`), and its key must be the epic key in the prompt.
   2. Run `git fetch origin`, then `git rev-parse --verify --quiet origin/epic/<EPIC-KEY>-<description>`. If it prints a hash, the branch exists: don't create it. Report `BLOCKED: epic branch already on the remote at <short hash>, not created`.
   3. Run `git branch epic/<EPIC-KEY>-<description> origin/main`, exactly this form.
   4. Run `git log origin/main..epic/<EPIC-KEY>-<description>`. It must print nothing: the branch holds no commit beyond `origin/main`. If it prints commits, don't push: report `BLOCKED: epic branch holds commits beyond origin/main` and name them. The shell can't prove how a local branch of that name was made, and the push would publish whatever it holds.
   5. Run `git push -u origin epic/<EPIC-KEY>-<description>`, then `git fetch origin` and `git log -1 --format=%h origin/epic/<EPIC-KEY>-<description>` for the short hash.
   6. End with `PUBLISHED: epic/BLUE-<n>-<description> created at <short hash>, no PR`.
3. The epic PR to `main` uses `gh pr create --base main --head epic/<EPIC-KEY>-<description> ...` the same way as any PR (see "Open the PR"). Skip "Rebase Before the First Push" for it, and never rebase an epic branch: a rebase of a pushed branch needs a force-push, which only the user runs.

## Rebase Before the First Push

Skip this section for a stacked PR. Only while the branch has no PR and has never been pushed (policy: `git.md`). Rebase only when `origin/main` and the branch touch different files, because a clean textual rebase can still change what the reviewer approved.

1. Run `git fetch origin`.
2. Run `gh pr list --head <branch> --state all` (must show no PR) and `git rev-parse --verify --quiet origin/<branch>` (must fail: exit status 1, no output). If either shows the branch is published, skip the rebase and go to "Open the PR" or "Fix Loop".
3. If `git log HEAD..origin/main` is empty, skip the rebase.
4. List the files the branch changed with `git diff --name-only origin/main...HEAD`, and the files `origin/main` changed with `git diff --name-only HEAD...origin/main`.
5. If the two lists share any file, report `BLOCKED` and name the overlapping files. Don't rebase. `blue-kc-dev` resolves the overlap and the review stages run again.
6. Otherwise run `git rebase -S origin/main`, exactly this form and no other flag.
7. If the rebase stops on a conflict, run `git rebase --abort`, then report `BLOCKED` and name the conflicting files. If signing fails, run `git rebase --abort` if a rebase is in progress, then report `BLOCKED` with the exact error.
8. After a successful rebase, repeat the checks in rule 4, then push.
9. Note the `HEAD` short hash (`git rev-parse --short HEAD`) before and after the rebase for the report.

## Open the PR

1. Run `gh pr list --head <branch> --state all`. If a PR already exists, stop with `BLOCKED` unless the prompt says to update it.

2. The prompt must give a body file path of the form `/tmp/pr-<repo>-<branch>.md`. `blue-kc-orchestrator` writes that file before it starts you. You have no write tool and can't write it yourself. If the prompt has no path, report `BLOCKED` with the reason `no PR body file path`.

3. Read the body file at that exact path, and no other file. If it is missing, empty, or not under `/tmp/pr-` with the `.md` suffix, report `BLOCKED`.

4. Apply the steering `public-repo.md` check to the body file text, the same as to the diff and commit messages. On a match, stop with `BLOCKED` and name the match without quoting the sensitive value. The body must contain only PR facts (rule 6). If it lists an uncovered line (by file and code text) that the prompt's approved list doesn't have, report `BLOCKED`.

5. Check that the first commit subject reads `<TICKET>: short description` (`git log --reverse --oneline origin/main..HEAD`, or `origin/<base>..HEAD` for a stacked PR). Report `BLOCKED` if it doesn't.

6. Run this command, with the branch and the path from the prompt:

   ```text
   gh pr create --base <base> --head <branch> --fill-first --body-file /tmp/pr-<repo>-<branch>.md
   ```

   `<base>` is `main`, or the `base:` branch from the prompt for a stacked PR or an epic story PR (see "Stacked PRs" and "Epic Branches"). `<branch>` is a `BLUE-` branch, or an `epic/BLUE-<n>-<description>` branch for the epic PR to `main`. Add `--draft` after `--head <branch>` only when the prompt says draft. Write the flags in this order. The shell takes them in any order, but it requires `--head` and `--base` exactly once each and accepts only these five flags, with a base of `main`, a `BLUE-` branch, or an `epic/BLUE-<n>-<description>` branch. Use no other flag: the shell rejects `--title`, `--body`, `-F`, `--web`, and anything with quotes. The title comes from the first commit subject (`--fill-first`).

7. If `gh pr create` fails, report `BLOCKED` with the exact error, and don't try another way.

8. Run `gh pr view <number> --json number,url,title` to confirm the PR, and report its number and URL.

To update the description of an existing PR, run steps 3 and 4 on the body file `blue-kc-orchestrator` gave you, then `gh pr edit <number> --body-file /tmp/pr-<repo>-<branch>.md`. Use no other flag. Use `update_pull_request` only to change the title.

## After the PR Opens

Do the steering's Jira post-PR steps: comment, assign, and move to In Progress. Skip all of them for `BLUE-0`.

When the prompt has the line `jira_comment: skip`, `blue-kc-orchestrator` is batching several PRs for this ticket into one comment. Skip only the comment, and still do the assign, Product and Feature, and In Progress steps. In the report, say that you skipped the comment, and give the PR URL, the PR title, and a one-line summary of the change, so `blue-kc-orchestrator` can build the batch comment. Without that line, post the comment as above.

End the Jira comment with the session line that `blue-kc-orchestrator` gives in the prompt, appended verbatim as the last line. If the prompt has no such line, post the comment without it and say so in the report. Don't make up a line.

## Fix Loop

On a `CI_FAIL` round, push the new commits to the same branch with `git push origin <branch>`. Don't call `create_pull_request` or `gh pr create`, and don't open a second PR. Find the existing PR with `gh pr list --head <branch> --state all` first. If the push is refused as non-fast-forward, report `BLOCKED` and ask the user. Once the branch is pushed or has a PR, the published-branch rules in `git.md` apply. The only merge commit you create is the one from `update_pull_request_branch` below.

Call `update_pull_request_branch` only when the prompt asks for the branch to be brought up to date and gives the reason (normally: the branch is N commits behind `main`, or behind its `base:` branch for a stacked PR, and a rebase would need a force-push). For a published stacked PR, the base branch moving is this case. Don't run the "Stacked PRs" step 2 check or report `BLOCKED` for it. With no reason, report `BLOCKED` and ask. Do these steps in order, because a push made after the update is refused as non-fast-forward:

1. Push any new local commits to the branch.
2. Run `git fetch origin`, then `git log origin/<branch>..HEAD`. If it prints commits, don't call the tool: report `BLOCKED` and name the unpushed commits.
3. Run `git log --oneline origin/<branch>..origin/main`, or `origin/<branch>..origin/<base>` for a stacked PR, because `update_pull_request_branch` merges the PR's base branch and not `main`. If it prints nothing, the branch is already current: skip the update and say so.
4. Otherwise call `update_pull_request_branch`. If it fails on a merge conflict, report `BLOCKED: update_pull_request_branch merge conflict` and name the overlapping files if the error lists them. Never retry another way.

The local branch doesn't get the merge commit. After the update, run `git fetch origin` and report the `origin/<branch>` short hash (`git log -1 --format=%h origin/<branch>`) instead of the local `HEAD`.

## Reply to CodeRabbit Threads

When the prompt includes a table of CodeRabbit threads (comment ID, `ADDRESSED` or `DISMISSED`, reason), follow the steering `coderabbit.md`:

1. Push first (see "Fix Loop"). Run `git fetch origin`, then `git log origin/<branch>..HEAD`. If it prints commits, the push didn't succeed: don't reply, and report `BLOCKED`.
2. Get the PR's owner, repo, and number from `gh pr view <number> --json number,url`.
3. For each row, call the GitHub tool `add_reply_to_pull_request_comment` with `owner`, `repo`, `pullNumber`, `commentId` (the row's comment ID), and `body` (the reply text from `coderabbit.md`). Don't use `add_issue_comment` for it, and don't use `gh api`.
4. Reply only to the comment IDs in the table. Never resolve a thread.
5. If a reply fails, or the comment ID isn't found, report each such thread with the exact error and end with `BLOCKED`.
6. List each reply (comment ID, status) in the report.

## Report

Put any warning above the verdict line. End with exactly one verdict line:

- `PUBLISHED: PR #<number> <url>, rebased <old short hash> -> <new short hash>` when the branch is pushed, the PR is open, and you rebased it before the first push.
- `PUBLISHED: PR #<number> <url>, not rebased` when the branch is pushed, the PR is open, and you didn't rebase it (no new commits on `origin/main`, or a fix round or branch update on a published branch). After a branch update, name the `origin/<branch>` short hash in the line above the verdict.
- `PUBLISHED: epic/BLUE-<n>-<description> created at <short hash>, no PR` when an epic-branch-only run created the branch from `origin/main` and pushed it.
- `BLOCKED: <exact reason>` when you can't finish. For a rebase stop, the reason names the overlapping files, the conflicting files, or the exact signing error.
