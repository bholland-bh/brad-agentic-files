# Blue KiroCrew Pipeline

The pipeline that `blue-kc` runs for planned work. `blue-kc` is the only agent that delegates. The stage agents never spawn anything.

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
2. `blue-kc`: relay the planner's questions or plan to the user. Send the answers back to `blue-kc-planner` until it returns a plan, then get the user's explicit approval.
3. `blue-kc-dev`: implement the approved plan on the ticket branch. Before it commits, it runs the repo's local checks (pre-commit, linters, formatters) and fixes failures. Fix-loop reruns of this stage run them again. It never pushes or opens a PR.
4. `blue-kc-reviewer`, plus `blue-kc-security` when the [Security Gate](#security-gate) passes, as parallel runs. Wait for all runs started.
5. `blue-kc-test`: runs unit, integration, and UI tests and coverage only, unless the [Test Gate](#test-gate) skips it. It doesn't run pre-commit, linters, or formatters.
6. `blue-kc-publisher`: rebase the unpublished branch onto `origin/main` when no changed files overlap (otherwise it returns `BLOCKED` naming the overlap or conflict, and stage 3 resolves it and the review stages run again), push the branch, and open a full PR, then do the Jira post-PR steps. Open a draft PR only if the user asked for a draft. For a published branch it never rebases, and it uses `update_pull_request_branch` only after its push, when the stage prompt asks for it and gives the reason (see [Keep Published Branches Current](#keep-published-branches-current)).
7. `blue-kc-ci-reviewer`. Skip this stage for draft PRs. It also lists the OPEN CodeRabbit review threads. A thread is OPEN when it is unresolved and either (a) no reply starts with `Addressed in ` or `Dismissed: `, or (b) a `coderabbitai[bot]` comment comes after the newest such reply and asks for a further change. A CodeRabbit acknowledgement or a recorded learning does not reopen it. Any OPEN thread makes the verdict `CI_FAIL` (see [CodeRabbit Threads](#coderabbit-threads)).

## Verdicts

| Stage | Verdict | Next step |
| -- | -- | -- |
| `blue-kc-planner` | `QUESTIONS` | Relay the questions to the user, then run `blue-kc-planner` again with the answers |
| `blue-kc-planner` | `PLAN_READY` | Show the plan to the user and wait for approval |
| `blue-kc-dev` | `IMPLEMENTED` | Continue to the next stage |
| `blue-kc-dev` | `BLOCKED` | Report the reason and ask the user how to proceed |
| `blue-kc-reviewer` | `APPROVED` | Continue once `blue-kc-security` also passes, or was skipped by the gate |
| `blue-kc-reviewer` | `NEEDS_CHANGES` | Back to stage 3 with the findings |
| `blue-kc-security` | `SECURITY_PASS` | Continue once `blue-kc-reviewer` also approves |
| `blue-kc-security` | `SECURITY_FINDINGS` | Back to stage 3 with the findings |
| `blue-kc-test` | `TESTS_PASS` | Continue to stage 6 (also when the test gate skipped stage 5) |
| `blue-kc-test` | `TESTS_FAIL` | Back to stage 3 with the failures |
| `blue-kc-publisher` | `PUBLISHED` | Continue to stage 7. For a draft PR, report done. Tell the user about any warning the publisher reported, and whether it rebased (the verdict line gives the old and new `HEAD`) |
| `blue-kc-publisher` | `BLOCKED` naming overlapping or conflicting files from the pre-push rebase, or a rebase signing error | Back to stage 3 with the files (or ask the user about the signing error). After the fix, run stages 4 and 5 again (each gate applies), then stage 6 |
| `blue-kc-publisher` | `BLOCKED` because `update_pull_request_branch` failed on a merge conflict | Show the user the overlapping files and offer the rebase plus force-push, which only the user approves and runs |
| `blue-kc-publisher` | `BLOCKED` for any other reason | Report the reason and ask the user how to proceed |
| `blue-kc-ci-reviewer` | `CI_PASS` | Report done |
| `blue-kc-ci-reviewer` | `CI_PENDING` | Report and stop |
| `blue-kc-ci-reviewer` | `CI_FAIL` | Back to stage 3 (with the CodeRabbit thread list, if it has one), then stages 4 and 5 (each gate applies), then `blue-kc-publisher` pushes to the same PR (and, if the branch is behind `main`, updates it in that same run after the push), then stage 7 |

## CodeRabbit Threads

The rules for every agent are in the steering `coderabbit.md`. The loop:

1. `blue-kc-ci-reviewer` returns `CI_FAIL` and lists each OPEN CodeRabbit thread: comment ID, `file:line`, the ask, and its URL. A thread is OPEN when it is unresolved and either (a) no reply starts with `Addressed in ` or `Dismissed: `, or (b) a `coderabbitai[bot]` comment comes after the newest such reply and asks for a further change. A CodeRabbit acknowledgement or a recorded learning does not reopen it. The reviewer reports which threads were reopened by (b). It lists replied-but-unresolved threads that are not OPEN separately, for information only, and they don't affect the verdict.
2. `blue-kc-dev` gets that list, fixes or dismisses each thread, and reports a table with the comment ID, `ADDRESSED` or `DISMISSED`, and the reason. It never replies on GitHub.
3. Stages 4 and 5 run as usual (each gate applies).
4. `blue-kc` shows the user every `DISMISSED` row and waits for approval. A dismissal the user rejects goes back to stage 3 as a fix. Don't start the publisher with a dismissal that the user hasn't approved.
5. `blue-kc-publisher` pushes, then replies on each thread in the table, and replies to no other thread. Run `blue-kc-ci-reviewer` again afterwards.

Replies don't count toward the 3-round fix cap. A thread reopened by (b) is a normal fix round and counts toward the cap. A publisher `BLOCKED` for a reply that failed goes to the user.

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
- When the gate passes, include the list of matching files in the `blue-kc-test` prompt so it knows what to run.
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

Findings go back to stage 3, and each fix reruns both the security gate and the test gate. Fix loops stop after 3 rounds. Then report the open findings and ask the user how to proceed.

`blue-kc-dev` must not rebase or amend a branch that was already published, but it may on an unpublished one (for example to resolve a rebase `BLOCKED` from stage 6). Fix rounds on a published branch add new commits. At the start of a fix round on a published branch, `blue-kc-dev` runs `git fetch origin` and `git merge --ff-only origin/<branch>`, so the local branch contains anything the publisher or GitHub added before it commits new work. If the fast-forward is refused, `blue-kc-dev` reports `BLOCKED`. A fast-forward is not a merge commit.

The history should stay linear where possible. `blue-kc-publisher` rebases before the first push when `origin/main` has new commits and no changed files overlap, and otherwise returns `BLOCKED` so stage 3 resolves it. A published branch is never left behind `main`. To bring it up to date, `blue-kc-dev` rebases it locally only when the user explicitly approved a force-push, and the user force-pushes it. Otherwise `blue-kc` has `blue-kc-publisher` call `update_pull_request_branch` (a merge commit on the remote branch only) after its push, as described in [Keep Published Branches Current](#keep-published-branches-current). The publisher never creates a merge commit any other way and never rebases a published branch. If a push is refused as non-fast-forward, `blue-kc-publisher` reports `BLOCKED` and asks the user. It never forces the push.

## Keep Published Branches Current

A published branch must not be left behind `main`. A rebase and force-push keeps the history linear, but agents never force-push, and the user force-pushes only when they approve it. Otherwise GitHub's update-branch merge brings the branch up to date. Its merge commit lands on the remote branch only. It is accepted because the alternative needs a force-push, which makes it the simplest solution under the linear-history preference.

`blue-kc` triggers the update and records the behind count. The count comes from one of these:

- `blue-kc-dev` reports `Behind main: <N>` with N above 0 for a published branch.
- After `git fetch origin`, `git rev-list --left-right --count origin/main...origin/<branch>` shows a first number above 0.

Order matters. The update adds a merge commit to the remote branch only, so a later push of local commits is refused as non-fast-forward, and `blue-kc-dev` can't recover from that. So the update runs only inside a `blue-kc-publisher` run, after that run's push, once `git log origin/<branch>..HEAD` is empty, and before stage 7. That is the stage 6 run, or the push run after a `CI_FAIL` fix round. It never runs before the publisher's push, and `blue-kc` never asks for an update while the local branch has unpushed commits. A run that only updates (no new commits) is allowed only when `blue-kc` has just run `git fetch origin` and `git log origin/<branch>..HEAD` printed nothing.

Put the count and the reason in the `blue-kc-publisher` stage prompt, and ask it to push first and then call `update_pull_request_branch`: "the branch is <N> commits behind main, and a rebase would need a force-push". Without a reason, the publisher returns `BLOCKED`. The publisher skips the update when the push left the branch current. `blue-kc-dev` never calls the tool. If more dev work follows, `blue-kc-dev` fast-forwards to the updated remote branch at the start of the round (see Fix Loops). If the user has approved a force-push instead, `blue-kc-dev` rebases and the user force-pushes.

Bound the loop:

- After an update, run stage 7 (`blue-kc-ci-reviewer`) once on the new head.
- Then run `git fetch origin` and `git rev-list --left-right --count origin/main...origin/<branch>` once. If the first number is still above 0, run at most one more update (with no unpushed local commits, as above), then stage 7 again.
- If the count is still above 0 after that, report the count to the user and stop. Don't loop.
- These updates don't count toward the 3-round fix cap.

If `update_pull_request_branch` fails on a merge conflict, the publisher returns `BLOCKED`. `blue-kc` shows the user the overlapping files and offers the rebase plus force-push, which only the user approves and runs.

## Stage Prompts

`spawn_run` sessions don't keep context, so every stage prompt must include:

- the full plan, or for `blue-kc-planner` the original request and any answers so far
- the ticket key
- the repo's absolute path
- the branch name
- the latest findings (for `blue-kc-dev`, the CodeRabbit thread list from `blue-kc-ci-reviewer`)
- the PR number, if one exists (`blue-kc-publisher` also needs whether the PR is a draft, and for each of `blue-kc-reviewer`, `blue-kc-security`, and `blue-kc-test` either its verdict line (`APPROVED`, `SECURITY_PASS`, `TESTS_PASS`) or why it didn't run. For `blue-kc-security` and `blue-kc-test`, that is the skip text from the [Security Gate](#security-gate) or the [Test Gate](#test-gate), copied exactly. `blue-kc-reviewer` and `blue-kc-security` can also be skipped by the user or by the small-change path in `blue-kc.md`: say which. Only the Test Gate can skip `blue-kc-test`. A stage with neither a verdict line nor a skip gets `BLOCKED` from the publisher)

For a CodeRabbit round, `blue-kc-publisher` also needs the thread table (comment ID, `ADDRESSED` or `DISMISSED`, reason, and the user's approval of each dismissal), the fix commit SHAs, and the PR number. It replies only to the comment IDs in that table.

Give `blue-kc-reviewer` the original request as well as the plan, so it can check for anything missed.

Split large plans into several `blue-kc-dev` calls, and check `git log` after each one.
