# Blue KiroCrew Pipeline

The pipeline that `blue-kc-orchestrator` runs for planned work. `blue-kc-orchestrator` is the only agent that delegates. The stage agents never spawn anything.

## Rules

- Run every stage with `spawn_run`, one stage per call, using `agent: <stage agent>` and `cwd: <repo path>`. Each run starts in its own process with that agent's own MCP servers, shell limits, and hooks.
- Never use `invoke_sub_agent` or `spawn_sub_agents`. They share this chat's MCP servers and limits, so KiroCrew refuses them.
- `spawn_run` accepts `cwd` only under KiroCrew's allowed roots (`~/workspace`, `~/workspaces`, `~/workplace`, `~/workplaces`). When the repo is elsewhere, omit `cwd` and name the repo's absolute path in the task.
- For a hard implementation job, pass `model: claude-opus-5.5` in that `spawn_run` call to `blue-kc-dev`.
- Pass `reasoning_effort` in every stage's `spawn_run` call, using the table in [Effort](#effort). Agent files have no effort field, and Kiro sets effort per model, so `spawn_run` is the only per-agent setting.
- `spawn_run` returns before the stage finishes. Wait for each run's completion event and read its final verdict line before you start the next stage.
- Start implementation only after the user explicitly approves the plan.

## Stages

1. `blue-kc-planner`: investigate the work and return either clarifying questions or an implementation plan.
2. `blue-kc-orchestrator`: relay the planner's questions or plan to the user. Send the answers back to `blue-kc-planner` until it returns a plan, then get the user's explicit approval.
3. `blue-kc-dev`: implement the approved plan on the ticket branch. Before it commits, it finds the repo's local checks itself (pre-commit, linters, formatters, static analysis), runs the ones the repo's CI runs, and fixes failures. Fix-loop reruns of this stage run them again. It runs the mutation check from the tests steering on the tests it added or changed. It never pushes or opens a PR.
4. `blue-kc-reviewer`, plus `blue-kc-security` when the [Security Gate](#security-gate) passes, as parallel runs. Wait for all runs started. Then, when `blue-kc-dev`'s "Uncoverable lines" list has entries the user hasn't approved, get the user's approval before stage 5 (see [Uncoverable Lines](#uncoverable-lines)).
5. `blue-kc-test`: runs unit, integration, and UI tests and coverage only, unless the [Test Gate](#test-gate) skips it. It also compiles test assets when the repo's CI does so before the tests. It doesn't run pre-commit, linters, static analysis, or formatters: `blue-kc-dev` owns those.
6. `blue-kc-publisher`: rebase the unpublished branch onto `origin/main` when no changed files overlap (otherwise it returns `BLOCKED` naming the overlap or conflict, and stage 3 resolves it and the review stages run again), push the branch, and open a full PR with `gh pr create` from the PR body file `blue-kc-orchestrator` wrote, then do the Jira post-PR steps. When the batch has more than one PR for the same ticket, see [One Jira Comment per Batch](#one-jira-comment-per-batch). Open a draft PR only if the user asked for a draft. For a published branch, see [Keep Published Branches Current](#keep-published-branches-current).
7. `blue-kc-ci-reviewer`. Skip this stage for draft PRs. It also lists the OPEN CodeRabbit review threads, and any OPEN thread makes the verdict `CI_FAIL` (see [CodeRabbit Threads](#coderabbit-threads)).

## Verdicts

| Stage | Verdict | Next step |
| -- | -- | -- |
| `blue-kc-planner` | `QUESTIONS` | Show the questions with `ask_question` (see [Planner Questions](#planner-questions)), then run `blue-kc-planner` again with the answers |
| `blue-kc-planner` | `PLAN_READY` | Show the plan to the user and wait for approval |
| `blue-kc-dev` | `IMPLEMENTED` | Continue to the next stage |
| `blue-kc-dev` | `IMPLEMENTED` with "Uncoverable lines" entries the user hasn't approved | After stage 4, show the user each new or changed entry, with the reviewer's `For the user` flags, and wait for approval. Don't start `blue-kc-test` before it (see [Uncoverable Lines](#uncoverable-lines)) |
| `blue-kc-dev` | `BLOCKED` | Report the reason and ask the user how to proceed |
| `blue-kc-reviewer` | `APPROVED` | Continue once `blue-kc-security` also passes, or was skipped by the gate |
| `blue-kc-reviewer` | `NEEDS_CHANGES` | Back to stage 3 with the findings |
| `blue-kc-security` | `SECURITY_PASS` | Continue once `blue-kc-reviewer` also approves |
| `blue-kc-security` | `SECURITY_FINDINGS` | Back to stage 3 with the findings |
| `blue-kc-test` | `TESTS_PASS` | Continue to stage 6 (also when the test gate skipped stage 5) |
| `blue-kc-test` | `TESTS_FAIL` | Back to stage 3 with the failures |
| `blue-kc-publisher` | `PUBLISHED` | Continue to stage 7. For a draft PR, report done. Tell the user about any warning the publisher reported, and whether it rebased (the verdict line gives the old and new `HEAD`) |
| `blue-kc-publisher` | `BLOCKED` naming overlapping or conflicting files from the pre-push rebase, or a rebase signing error | Back to stage 3 with the files (or ask the user about the signing error). After the fix, run stages 4 and 5 again (each gate applies), then stage 6 |
| `blue-kc-publisher` | `BLOCKED` because `update_pull_request_branch` failed on a merge conflict | Show the user the overlapping files and offer the rebase plus force-push: the user approves and runs the force-push, and `blue-kc-dev` does the local rebase |
| `blue-kc-publisher` | `BLOCKED` for any other reason | Report the reason and ask the user how to proceed |
| `blue-kc-ci-reviewer` | `CI_PASS` | Report done. If no push or branch update follows, remove this PR's `ci-watch` job as [CI Watch](#ci-watch) says |
| `blue-kc-ci-reviewer` | `CI_PENDING` | Send the user the pending report, then follow [CI Watch](#ci-watch) |
| `blue-kc-ci-reviewer` | `CI_FAIL` | Remove a `ci-watch` job left on this head ([CI Watch](#ci-watch)). Back to stage 3 (with the CodeRabbit thread list, if it has one), then stages 4 and 5 (each gate applies), then `blue-kc-publisher` pushes to the same PR (and, if the branch is behind `main`, updates it in that same run after the push), then stage 7 |

## Planner Questions

On `QUESTIONS`, show the questions to the user with the `ask_question` tool. Never answer a planner question for the user.

1. Show at most 10 questions per round. Split them, in the planner's order, into cards of up to 4 questions per card (a tool limit), show the cards one after another, and wait for each card's answers. Map the planner's fields onto the card: the badge is the card's `header`, the question is `question`, each choice label is `options[].label`, its one-line gloss is `options[].description`, and `multiSelect` is set for a question the planner flagged as allowing several choices. Keep the `(recommended)` mark in that choice's label, and list that choice first.
2. The card's free-text field is how the user gives a custom answer. Don't add an "other" choice yourself.
3. Run `blue-kc-planner` again with a new `spawn_run`. Its prompt holds the original request, every earlier question and answer, and the new answers from all cards (the tool results), because the planner keeps no context between runs.
4. Handle this per card: if a card is dismissed, times out, or can't be shown, or the user replied in chat, apply the rules below to the questions of that card only, and keep the answers already given. When the user replied in chat instead of using the card, read that message as the answer and don't ask again. If it isn't an answer, ask once in plain text. When the card is dismissed, times out, or can't be shown, ask in plain text and end the message with one `[OPTIONS: a | b | c]` line. Write each label in the user's voice, short and self-contained. Then read their next message as the answer.
5. A round with a single question may skip the card and use the `[OPTIONS: ...]` line.

## CodeRabbit Threads

The rules for every agent are in the steering `coderabbit.md`. The loop:

1. `blue-kc-ci-reviewer` returns `CI_FAIL` and lists each OPEN CodeRabbit thread: comment ID, `file:line`, the ask, and its URL. OPEN, and reopened by (b), are defined under "Find the Threads" in `coderabbit.md`. The reviewer reports which threads were reopened by (b). It lists replied-but-unresolved threads that are not OPEN separately, for information only, and they don't affect the verdict.
2. `blue-kc-dev` gets that list, fixes or dismisses each thread, and reports a table with the comment ID, `ADDRESSED` or `DISMISSED`, and the reason. It never replies on GitHub.
3. Stages 4 and 5 run as usual (each gate applies).
4. `blue-kc-orchestrator` shows the user every `DISMISSED` row and waits for approval. A dismissal the user rejects goes back to stage 3 as a fix. Don't start the publisher with a dismissal that the user hasn't approved.
5. `blue-kc-publisher` pushes, then replies on each thread in the table, and replies to no other thread. Run `blue-kc-ci-reviewer` again afterwards.

Replies don't count toward the fix loop limit in [Loop Limits](#loop-limits). A thread reopened by (b) is a normal fix round and counts toward the cap. A publisher `BLOCKED` for a reply that failed goes to the user.

## Uncoverable Lines

The rules for every agent are in the steering `tests.md` ("Uncoverable Code"). `blue-kc-dev` proposes, `blue-kc-reviewer` advises, and the user approves. The loop:

1. `blue-kc-dev` reports an "Uncoverable lines" list for the whole branch diff: for each line that can't be covered, `file:line`, the line's code text (trimmed, exact, short), and the reason, or `none`.
2. Stage 4 runs as usual. `blue-kc-reviewer` flags a weak reason, a code text that isn't that line, a line that a Test Quality test could cover, or a list that covers much of the diff, under a `For the user` heading in its report. Those flags alone don't make its verdict `NEEDS_CHANGES`, and it never approves.
3. When the list has entries the user hasn't approved, `blue-kc-orchestrator` shows the user each new or changed entry (`file:line`, the code text, the reason, and any flag from the reviewer's `For the user` heading) and waits for explicit approval of each one. Silence is not approval. Approval attaches to the file, the code text, and the reason. An entry the user approved earlier stays approved while its file, code text, and reason are unchanged, so show only new or changed entries. A new code text or reason makes a new or changed entry. A change to only the line number is not a change: keep the approval, use the new number in the approved list, and tell the user.
4. A rejected entry goes back to stage 3 as a fix, with the user's decisions. It counts as a fix round in [Loop Limits](#loop-limits). Stages 4 and 5 run again as usual (each gate applies), and the approval step again for any new or changed entry.
5. Don't start `blue-kc-test` while any entry is unapproved. `blue-kc-test`, `blue-kc-ci-reviewer`, and `blue-kc-publisher` get only the approved list (or `none`), each entry with its `file:line`, code text, and reason, and the prompt says it was approved by the user. `blue-kc-test` and `blue-kc-ci-reviewer` match an approved entry by its file and code text, and the number is only a hint. They report a matched entry as matched, and an entry whose code text no longer exists in that file as stale, which exempts nothing. `blue-kc-reviewer` and `blue-kc-dev` get the full proposed list.
6. When the user can't be reached (a cron or another unattended run), stop at the approval and report the proposed entries. Never approve for the user.

## CI Watch

`blue-kc-ci-reviewer` reads CI once and returns a verdict. It never watches. On `CI_PENDING` for a non-draft PR, `blue-kc-orchestrator` adds one cron job per head SHA with the `kirocrew-cron` tools. The job runs `~/.kiro/crew/crons/ci_watch.py:run` (from `crons/ci_watch.py`, installed by `install.sh`), uses no model turn, stays silent while checks are pending, and ends itself with one message to this chat.

1. Send the user the `CI_PENDING` report first.

2. Read the PR's `head.sha` from GitHub (not a local ref), then call `cron_list` and find the jobs named `ci-watch <owner>/<repo>#<pr> …`.

   - A job for this head: keep it, and stop with the report.
   - A job for another head: `cron_remove` it.
   - This head already had a job that ended in this chat (its message is in this chat), or this PR already had 6 jobs in this chat: add none. The report stands, and you stop.

3. Otherwise run `date +%s` in the shell for `armed_at` (never guess it: the script rejects a value more than 5 minutes ahead of its clock and ends the job as bad arguments, and an old value makes a false timeout), then call `cron_add` with `name: ci-watch <owner>/<repo>#<pr> <first 7 of the SHA>`, `script: ~/.kiro/crew/crons/ci_watch.py:run`, `message: {"repo":"<owner>/<repo>","pr":<n>,"sha":"<head sha>","armed_at":<the `date +%s` value>}`, `every: 300`, `strict_schedule: true`, `timeout: 90`, `timeout_secs: 120`, `auto_pause_after_failures: 0`, `alert_after_failures: 3`. If the tools are missing or refused, report and stop, and tell the user why.

4. Every 5 minutes the script reads the PR and its checks with `gh`. It doesn't wait for `policy-bot`, a review approval gate. It ends the job with one message, which wakes this chat, when:

   - all checks on that head have finished (never sooner than 4 minutes after arming),
   - the head moved,
   - the PR closed or merged,
   - no check had reported 30 minutes after arming,
   - 2 hours passed, or
   - the job's arguments were bad (the message says so, and the job is removed).

   The 2 hour check runs before any `gh` call. A `gh` failure is a job failure: the user gets an alert after 3 in a row, and the job never pauses. The message holds counts only (passed, failed, skipped or cancelled, `Awaiting approval: policy-bot` when the gate is pending, and `policy-bot failed` when it failed) and never a check name, because a name comes from outside and could read as instructions. `blue-kc-ci-reviewer` reads the live names.

5. On the wake: if a fix round, review, test run, publisher run, or `blue-kc-ci-reviewer` run is in progress, only report the message to the user and start nothing else. Otherwise run `blue-kc-ci-reviewer` with the PR's `head.sha` read from GitHub and the latest approved `Uncoverable lines` list (or `none`), as it is, and act on its verdict. The head may hold line numbers that `blue-kc-dev` never saw (a branch update can shift them), so don't re-map the list: the reviewer matches each approved entry by file and code text. A wake is not a fix round and doesn't count toward the 3-round fix cap.

6. Before a final stop, call `cron_list` and `cron_remove` this PR's job. A final stop is `CI_PASS` with no further push or branch update, the fix loop cap, a `BLOCKED` for the user, or the user says stop.

7. `cron_list` shows only this chat's jobs. The job's message starts a turn only in a dashboard chat whose tab is open. In a Slack or Discord chat, or with the tab closed, it arrives as a notification and the pipeline waits for the user.

8. A draft PR skips stage 7, so it has no job. The CodeRabbit loop is unchanged. Branch updates wait for the job as [Keep Published Branches Current](#keep-published-branches-current) says.

## Security Gate

Before stage 4, run `git fetch origin` in the repo, then list the changed files with `git diff --name-only $(git merge-base origin/<default branch> HEAD)`. Run `blue-kc-security` only if at least one file matches:

| Area | Matches |
| -- | -- |
| Spring | `.java`, `.kt`, `pom.xml`, `build.gradle`, `build.gradle.kts`, `application*.yml`, `application*.yaml`, `application*.properties` |
| Rails and Ruby | `.rb`, `.erb`, `.rake`, `Gemfile`, `Gemfile.lock` |
| JavaScript and TypeScript | `.js`, `.jsx`, `.ts`, `.tsx`, `.mjs`, `.cjs`, `package.json`, lockfiles (`package-lock.json`, `yarn.lock`, `pnpm-lock.yaml`) |
| Flux and Kubernetes | manifests with `apiVersion` and `kind` (including Flux `HelmRelease`, `Kustomization`, `GitRepository`), Helm charts (`Chart.yaml`, `values*.yaml`, `templates/`), `kustomization.yaml` |
| Terraform and OpenTofu | `.tf`, `.tfvars`, `.tofu` |
| Containers and CI | `Dockerfile*`, `Jenkinsfile*`, `.github/workflows/*.yml`, `.github/workflows/*.yaml` |

- When the gate passes, include the matching file list in the `blue-kc-security` prompt so it knows its scope.
- When no file matches (docs, Markdown, agent config, steering), skip `blue-kc-security`, say "security skipped: no application or infrastructure files changed" in the report to the user, and continue as if it passed.
- File names without a leading dot (`Dockerfile*`, `Gemfile`, `Jenkinsfile*`) match the last path segment at any depth.
- Security stays at stage 4, in parallel with `blue-kc-reviewer`. A later security fix would force reviewer and test reruns.

## Test Gate

Before stage 5, look for test files with read-only commands (`git ls-files`). This gate is repo-level, not diff-level, and it keys on tests only. Pre-commit, linters, and formatters belong to `blue-kc-dev` at stage 3. Run `blue-kc-test` if at least one of these exists:

| Area | Matches |
| -- | -- |
| Test directories and configs | `src/test/`, `test/`, `tests/`, `spec/`, `__tests__/`, `e2e/`, `cypress/`, `playwright.config.*` |
| Test files | `*.test.*`, `*.spec.*`, `*_test.*`, `*_spec.rb`, `*Test.java`, `*IT.java`, `*.tftest.hcl` |

- Directory and file patterns match at any depth, not only at the repo root. Find them with `git ls-files`.
- When the gate passes, include the list of matching files in the `blue-kc-test` prompt so it knows what to run, and pass the names of the new tests and the "Uncoverable lines" entries the user approved (or `none`), as [Uncoverable Lines](#uncoverable-lines) says.
- When nothing matches, skip `blue-kc-test`, say "tests skipped: no unit, integration, or UI tests in this repo" in the report to the user, and continue to stage 6 as if it passed.
- CI (stage 7) is unaffected by this gate.

## Effort

| Stage agent | `reasoning_effort` | Why |
| -- | -- | -- |
| `blue-kc-planner` | `high` | A wrong plan costs every later stage |
| `blue-kc-dev` | `medium` | The plan is already written. Use `high` for a hard job, together with `model: claude-opus-5.5` |
| `blue-kc-reviewer` | `high` | Checks the diff against the task and plan for gaps |
| `blue-kc-security` | `xhigh` | Missed findings are the costly error. Use `max` for auth, IAM, or secrets changes |
| `blue-kc-test` | `low` | Runs commands and reports results |
| `blue-kc-publisher` | `low` | Pushes, opens the PR, and fills a template from known results |
| `blue-kc-ci-reviewer` | `low` | Reads check results and quotes the failing log |

A model that doesn't support a level ignores it. On a fix-loop round, raise `blue-kc-dev` one level.

## Fix Loops

Findings go back to stage 3, and each fix reruns both the security gate and the test gate. The limits are in [Loop Limits](#loop-limits).

Branch policy (linear history, rebase, force-push, merge commits) is in the `git.md` steering. `blue-kc-dev` may rebase or amend an unpublished branch (for example to resolve a rebase `BLOCKED` from stage 6). Fix rounds on a published branch add new commits, after `blue-kc-dev` fast-forwards to the remote branch (its prompt has the steps). `blue-kc-publisher` rebases before the first push when `origin/main` has new commits and no changed files overlap, and otherwise returns `BLOCKED` so stage 3 resolves it. A published branch is brought up to date as described in [Keep Published Branches Current](#keep-published-branches-current).

## Loop Limits

| Loop | Limit | At the limit |
| -- | -- | -- |
| Fix loop (findings back to stage 3) | 3 rounds | Report the open findings and ask the user how to proceed |
| Branch update (`update_pull_request_branch`) | At most 2 per PR. Not counted in the 3 fix rounds | Report the behind count to the user and stop |
| CI watch (`ci-watch` cron job, after `CI_PENDING`) | One job per head SHA, at most 6 per PR in this chat. Checks every 5 minutes with no model turn, one wake per job, 2 hour cap, 30 minutes with no checks. Not counted in the 3 fix rounds | The job removes itself and its message says why. A head whose job ended gets no new one: report and stop |
| Draft PR | Not a loop | Skips stage 7, so no watch job |

## Keep Published Branches Current

A published branch must not be left behind `main`. The `git.md` steering has the policy: GitHub's update-branch merge, because a rebase would need a force-push.

`blue-kc-orchestrator` triggers the update and records the behind count. The count comes from one of these:

- `blue-kc-dev` reports `Behind main: <N>` with N above 0 for a published branch.
- After `git fetch origin`, `git rev-list --left-right --count origin/main...origin/<branch>` shows a first number above 0.

Order matters. The update adds a merge commit to the remote branch only, so a later push of local commits is refused as non-fast-forward, and `blue-kc-dev` can't recover from that. So the update runs only inside a `blue-kc-publisher` run, after that run's push, once `git log origin/<branch>..HEAD` is empty, and before stage 7. That is the stage 6 run, or the push run after a `CI_FAIL` fix round. It never runs before the publisher's push, and `blue-kc-orchestrator` never asks for an update while the local branch has unpushed commits. A run that only updates (no new commits) is allowed only when `blue-kc-orchestrator` has just run `git fetch origin` and `git log origin/<branch>..HEAD` printed nothing.

Put the count and the reason in the `blue-kc-publisher` stage prompt, and ask it to push first and then call `update_pull_request_branch`: "the branch is <N> commits behind main, and a rebase would need a force-push". Without a reason, the publisher returns `BLOCKED`. The publisher skips the update when the push left the branch current. If more dev work follows, `blue-kc-dev` fast-forwards to the updated remote branch at the start of the round.

Bound the loop:

- After an update, run stage 7 (`blue-kc-ci-reviewer`) once on the new head, with the latest approved `Uncoverable lines` list as it is. Matching by code text needs no remap when `main`'s changes shifted line numbers. An entry whose code text `main` changed is reported as stale, and its line is no longer exempt.
- Then run `git fetch origin` and `git rev-list --left-right --count origin/main...origin/<branch>` once. If the first number is still above 0, run at most one more update (with no unpushed local commits, as above), then stage 7 again.
- If the count is still above 0 after that, report the count to the user and stop. Don't loop. The cap is in [Loop Limits](#loop-limits).
- While a `ci-watch` job runs on the pending head, don't check the behind count and don't run a second update. Do both once stage 7 gives a verdict other than `CI_PENDING`, or the job has ended. The update limit of 2 per PR still applies.
- A `CI_PENDING` after an update adds a job for the new head ([CI Watch](#ci-watch)). Remove the job only when no push or update follows, after the final report.

## One Jira Comment per Batch

`blue-kc-publisher` runs once per PR, so it can't know the batch. `blue-kc-orchestrator` knows it, and follows the steering `blue-jira.md` ("one comment per ticket per batch"). `BLUE-0` skips every Jira step.

- Exactly one PR for the ticket: the publisher posts the comment, as before.
- More than one PR for the same ticket (the PRs `blue-kc-orchestrator` knows will open in this chat): put `jira_comment: skip` in each of those publisher prompts. When the batch ends (see below), post ONE comment on the ticket with `addCommentToJiraIssue`. List each opened PR on one line (repo, link, title, one-line summary, taken from the publishers' reports), and end with one session line with every run id that produced the work.
- The batch ends when every publisher run in it returned `PUBLISHED`, or the user dropped a blocked one or told you to go on without it. Post nothing while a publisher in the batch is `BLOCKED` and waiting on the user or a fix round. When the batch ends, the comment lists only the PRs that opened. Tell the user which PRs the comment lists and which are missing.
- A publisher rerun before the batch comment is posted keeps `jira_comment: skip`, and its PR joins the batch. A publisher rerun after the batch comment was posted gets no `jira_comment: skip` and posts its own comment for its PR.
- Unsure whether more PRs for the ticket follow: wait for the batch to finish before commenting. A PR opened later, outside the batch, gets its own comment.

## Stage Prompts

`spawn_run` sessions don't keep context, so every stage prompt must include:

- the full plan, or for `blue-kc-planner` the original request and any answers so far
- the ticket key
- the repo's absolute path
- the branch name
- the latest findings (for `blue-kc-dev`, the CodeRabbit thread list from `blue-kc-ci-reviewer`, and in a fix round its own previous "Uncoverable lines" list, or `none`, with the user's approved or rejected decision on each entry)
- for `blue-kc-publisher`, the PR body file path. Name the file after the repo and the branch, with each `/` in the branch replaced by `-` (`/tmp/pr-<repo>-<branch>.md`), so two branches of one repo, such as two `BLUE-0` branches, never share a file. Delete any existing file or symlink at that path first (`rm`, never write through it), then write the file from the repo's PR template (`pull_request_template.md` or `.github/PULL_REQUEST_TEMPLATE`, if any), the stage verdicts, the coverage numbers, each approved "Uncoverable lines" entry with its code text and reason and the words "approved by the user", and the mutation check result per the steering `tests.md`, and the ticket key, with PR facts only (see the steering `public-repo.md`). The publisher has no write tool and uses `gh pr create` or `gh pr edit` with that path. The publisher reports `BLOCKED` without a path, so always give one.
- for `blue-kc-publisher`, the session line `KiroCrew: chat <session_key>; runs <agent>=<run id>, ...`. Build it from this chat's session key (the chat's entry in `list_sessions`) and the run ids of the stage runs so far (planner, dev, reviewer, security, test). Leave out a run whose id is unknown. The publisher's own run id isn't known before it starts, so it isn't in the line
- for `blue-kc-publisher`, the line `jira_comment: skip` when this run is one of several PRs for the same ticket in the batch (see [One Jira Comment per Batch](#one-jira-comment-per-batch)). Leave it out for a lone PR
- for `blue-kc-ci-reviewer`, the PR head SHA (the PR's `head.sha` read from GitHub)
- the PR number, if one exists (`blue-kc-publisher` also needs whether the PR is a draft, and for each of `blue-kc-reviewer`, `blue-kc-security`, and `blue-kc-test` either its verdict line (`APPROVED`, `SECURITY_PASS`, `TESTS_PASS`) or why it didn't run. For `blue-kc-security` and `blue-kc-test`, that is the skip text from the [Security Gate](#security-gate) or the [Test Gate](#test-gate), copied exactly. `blue-kc-reviewer` and `blue-kc-security` can also be skipped by the user or by the small-change path in `blue-kc-orchestrator.md`: say which. Only the Test Gate can skip `blue-kc-test`. A stage with neither a verdict line nor a skip gets `BLOCKED` from the publisher)

For a CodeRabbit round, `blue-kc-publisher` also needs the thread table (comment ID, `ADDRESSED` or `DISMISSED`, reason, and the user's approval of each dismissal), the fix commit SHAs, and the PR number. It replies only to the comment IDs in that table.

Give `blue-kc-reviewer` the original request, the plan, and `blue-kc-dev`'s mutation check table. Give `blue-kc-reviewer` the latest full proposed "Uncoverable lines" list (or `none`) from `blue-kc-dev`'s newest report. It covers the whole branch diff, so the newest one replaces any earlier list. Give `blue-kc-test`, `blue-kc-ci-reviewer`, and `blue-kc-publisher` only the entries of that list the user approved (or `none`), each with its `file:line`, code text, and reason, and say they were approved by the user.

Split large plans into several `blue-kc-dev` calls, and check `git log` after each one.
