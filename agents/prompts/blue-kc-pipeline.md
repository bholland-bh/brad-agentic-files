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
3. `blue-kc-dev`: implement the approved plan on the ticket branch. Before it commits, it finds the repo's local checks itself (pre-commit, linters, formatters, static analysis), runs the ones the repo's CI runs, and fixes failures. Fix-loop reruns of this stage run them again. It never pushes or opens a PR.
4. `blue-kc-reviewer`, plus `blue-kc-security` when the [Security Gate](#security-gate) passes, as parallel runs. Wait for all runs started.
5. `blue-kc-test`: runs unit, integration, and UI tests and coverage only, unless the [Test Gate](#test-gate) skips it. It also compiles test assets when the repo's CI does so before the tests. It doesn't run pre-commit, linters, static analysis, or formatters: `blue-kc-dev` owns those.
6. `blue-kc-publisher`: rebase the unpublished branch onto `origin/main` when no changed files overlap (otherwise it returns `BLOCKED` naming the overlap or conflict, and stage 3 resolves it and the review stages run again), push the branch, and open a full PR with `gh pr create` from the PR body file `blue-kc-orchestrator` wrote, then do the Jira post-PR steps. Open a draft PR only if the user asked for a draft. For a published branch, see [Keep Published Branches Current](#keep-published-branches-current).
7. `blue-kc-ci-reviewer`. Skip this stage for draft PRs. It also lists the OPEN CodeRabbit review threads, and any OPEN thread makes the verdict `CI_FAIL` (see [CodeRabbit Threads](#coderabbit-threads)).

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
| `blue-kc-publisher` | `BLOCKED` because `update_pull_request_branch` failed on a merge conflict | Show the user the overlapping files and offer the rebase plus force-push: the user approves and runs the force-push, and `blue-kc-dev` does the local rebase |
| `blue-kc-publisher` | `BLOCKED` for any other reason | Report the reason and ask the user how to proceed |
| `blue-kc-ci-reviewer` | `CI_PASS` | Report done, then end the watch as [CI Watcher](#ci-watcher) says, if one is armed |
| `blue-kc-ci-reviewer` | `CI_PENDING` | Send the user the pending report, then call `monitor_inspect`. A watch armed on this PR: keep it, don't call `monitor_watch`, and go back to waiting. A watch on this PR that already ended in this chat: don't arm another, and stop with the report sent. Never armed on this PR in this chat: arm one as in [CI Watcher](#ci-watcher). If the tool is missing or refused, or a monitor is armed on another PR, report and stop, and tell the user why |
| `blue-kc-ci-reviewer` | `CI_FAIL` | Keep the watch. Back to stage 3 (with the CodeRabbit thread list, if it has one), then stages 4 and 5 (each gate applies), then `blue-kc-publisher` pushes to the same PR (and, if the branch is behind `main`, updates it in that same run after the push), then stage 7 |

## CodeRabbit Threads

The rules for every agent are in the steering `coderabbit.md`. The loop:

1. `blue-kc-ci-reviewer` returns `CI_FAIL` and lists each OPEN CodeRabbit thread: comment ID, `file:line`, the ask, and its URL. OPEN, and reopened by (b), are defined under "Find the Threads" in `coderabbit.md`. The reviewer reports which threads were reopened by (b). It lists replied-but-unresolved threads that are not OPEN separately, for information only, and they don't affect the verdict.
2. `blue-kc-dev` gets that list, fixes or dismisses each thread, and reports a table with the comment ID, `ADDRESSED` or `DISMISSED`, and the reason. It never replies on GitHub.
3. Stages 4 and 5 run as usual (each gate applies).
4. `blue-kc-orchestrator` shows the user every `DISMISSED` row and waits for approval. A dismissal the user rejects goes back to stage 3 as a fix. Don't start the publisher with a dismissal that the user hasn't approved.
5. `blue-kc-publisher` pushes, then replies on each thread in the table, and replies to no other thread. Run `blue-kc-ci-reviewer` again afterwards.

Replies don't count toward the fix loop limit in [Loop Limits](#loop-limits). A thread reopened by (b) is a normal fix round and counts toward the cap. A publisher `BLOCKED` for a reply that failed goes to the user.

## CI Watcher

`blue-kc-ci-reviewer` reads CI once and returns a verdict. It never uses a watcher. On `CI_PENDING` for a non-draft PR, `blue-kc-orchestrator` arms one watch per PR, once, with the `monitor_watch` tool of `kirocrew-core`. The tool exists only in dashboard, Slack, and Discord sessions.

1. Send the user the `CI_PENDING` report first. It stands if the watch ends without waking the session.
2. Call `monitor_inspect`. It is the one check for every case. If `monitor_watch` is missing or refused (for example in a CLI session), or a monitor is armed on another PR, report and stop, and tell the user why. If a watch is armed on this PR, keep it, don't call `monitor_watch`, and send only the `CI_PENDING` report. If a watch on this PR already ended in this chat (it used its 6 wakes, hit the 2 hour cap, or was stopped), don't arm another: the `CI_PENDING` report stands, and you stop. A monitor that has ended can still show in `monitor_inspect` with its outcome. If it shows no monitor at all, treat the PR as never armed in this chat, unless you armed a watch on it earlier in this chat (you know that from this chat), and then treat that watch as ended. That holds for every later `CI_PENDING`: a pending wake, and the stage 7 run after a `CI_FAIL` fix push or a branch update. Call `monitor_watch` only when this PR has never had a watch in this chat.
3. Arm it with `kind: github_pull_request`, `target: <PR URL>`, `objective: review_ready`, `interval_secs: 300`, `max_agent_turns: 6`, `max_runtime_secs: 7200`, and these `wake_instructions`: "Run `git fetch origin` and read the PR's `head.sha` from GitHub (not a local ref). If a fix round, review, test run, publisher run, or `blue-kc-ci-reviewer` run is in progress, only report this wake's news to the user and start nothing else. Otherwise run `blue-kc-ci-reviewer` with that SHA and act on its verdict per `blue-kc-pipeline.md`. Never call `monitor_watch` from a wake, and call `monitor_stop` only after the final report. Report to the user."
4. The watch probes every 5 minutes, wakes the session at most 6 times, and ends after 2 hours. A probe costs no model turn. A wake does. It wakes the session when a new revision needs action, once when the checks finish green outside draft, and when another person comments or reviews. Whether checks that finish red wake it is unverified. If a wake finds the checks still pending or failed and no later wake comes, the `CI_PENDING` report stands.
5. On each wake, run `blue-kc-ci-reviewer` with the PR's `head.sha`, read from GitHub (not a local ref), in the stage prompt. A check counts as a pass only when it ran on that commit. A check for an older commit is pending. A wake is not a fix round and doesn't count toward the 3-round fix cap. While a fix round, a review, a test run, a publisher run, or a `blue-kc-ci-reviewer` run is in progress, a wake only reports its news to the user and starts nothing else. That prevents a second `blue-kc-ci-reviewer` run, which could return a second `CI_FAIL`, start a second `blue-kc-dev` run on the same branch, and count two fix rounds.
6. One watch per PR. Keep it across fix pushes and branch updates, and re-read the PR's `head.sha` from GitHub on each wake. The target (the PR URL) doesn't change on a push, so revise the watch with `monitor_update` only when its wake instructions or limits need to change, not on every push. Never stop it and start another from a woken turn: nothing may be watching afterwards. A new head SHA doesn't reset the 6 wakes.
7. On `CI_FAIL`, keep the watch and take the normal fix path from the orchestrator's turn. The watch isn't stopped here because `monitor_stop` from a woken turn may leave nothing watching the fix push.
8. The watch ends on `CI_PASS` with no further push or branch update, after 6 wakes, at the 2 hour cap, or when the user says stop. An ended watch is not re-armed on that PR in this chat: a later `CI_PENDING` gets the report only (item 2). On `CI_PASS`, call `monitor_stop` only when no further push or branch update follows. The second `update_pull_request_branch` in [Keep Published Branches Current](#keep-published-branches-current) is such a follow-on: if one follows, keep the watch for that stage 7 run. Always call `monitor_stop` as a later step, after the final report to the user.
9. A repo whose PRs never get checks keeps the watch until the 2 hour cap. Each report to the user then says "no checks yet". A draft PR skips stage 7, so it has no watch. The CodeRabbit loop is unchanged. Branch updates wait for the watch as described in [Keep Published Branches Current](#keep-published-branches-current).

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

Findings go back to stage 3, and each fix reruns both the security gate and the test gate. The limits are in [Loop Limits](#loop-limits).

Branch policy (linear history, rebase, force-push, merge commits) is in the `git.md` steering. `blue-kc-dev` may rebase or amend an unpublished branch (for example to resolve a rebase `BLOCKED` from stage 6). Fix rounds on a published branch add new commits, after `blue-kc-dev` fast-forwards to the remote branch (its prompt has the steps). `blue-kc-publisher` rebases before the first push when `origin/main` has new commits and no changed files overlap, and otherwise returns `BLOCKED` so stage 3 resolves it. A published branch is brought up to date as described in [Keep Published Branches Current](#keep-published-branches-current).

## Loop Limits

| Loop | Limit | At the limit |
| -- | -- | -- |
| Fix loop (findings back to stage 3) | 3 rounds | Report the open findings and ask the user how to proceed |
| Branch update (`update_pull_request_branch`) | At most 2 per PR. Not counted in the 3 fix rounds | Report the behind count to the user and stop |
| CI watch (`monitor_watch`, after `CI_PENDING`) | One watch per PR, armed once. An ended watch is not re-armed. Probes every 5 minutes, at most 6 wakes, 2 hour cap. Not counted in the 3 fix rounds | The watch ends. Report the pending checks to the user and stop |
| Draft PR | Not a loop | Skips stage 7, so no watcher |

## Keep Published Branches Current

A published branch must not be left behind `main`. The `git.md` steering has the policy: GitHub's update-branch merge, because a rebase would need a force-push.

`blue-kc-orchestrator` triggers the update and records the behind count. The count comes from one of these:

- `blue-kc-dev` reports `Behind main: <N>` with N above 0 for a published branch.
- After `git fetch origin`, `git rev-list --left-right --count origin/main...origin/<branch>` shows a first number above 0.

Order matters. The update adds a merge commit to the remote branch only, so a later push of local commits is refused as non-fast-forward, and `blue-kc-dev` can't recover from that. So the update runs only inside a `blue-kc-publisher` run, after that run's push, once `git log origin/<branch>..HEAD` is empty, and before stage 7. That is the stage 6 run, or the push run after a `CI_FAIL` fix round. It never runs before the publisher's push, and `blue-kc-orchestrator` never asks for an update while the local branch has unpushed commits. A run that only updates (no new commits) is allowed only when `blue-kc-orchestrator` has just run `git fetch origin` and `git log origin/<branch>..HEAD` printed nothing.

Put the count and the reason in the `blue-kc-publisher` stage prompt, and ask it to push first and then call `update_pull_request_branch`: "the branch is <N> commits behind main, and a rebase would need a force-push". Without a reason, the publisher returns `BLOCKED`. The publisher skips the update when the push left the branch current. If more dev work follows, `blue-kc-dev` fast-forwards to the updated remote branch at the start of the round.

Bound the loop:

- After an update, run stage 7 (`blue-kc-ci-reviewer`) once on the new head.
- Then run `git fetch origin` and `git rev-list --left-right --count origin/main...origin/<branch>` once. If the first number is still above 0, run at most one more update (with no unpushed local commits, as above), then stage 7 again.
- If the count is still above 0 after that, report the count to the user and stop. Don't loop. The cap is in [Loop Limits](#loop-limits).
- While a [CI Watcher](#ci-watcher) is armed on a pending head, don't check the behind count and don't run a second update. Do both once the watch has delivered a verdict other than `CI_PENDING`, or has ended. An ended watch is not re-armed, so a `CI_PENDING` after that gets the report only. The watch's own bound is its 6 wakes and 2 hour cap, and the update limit of 2 per PR still applies.
- A `CI_PASS` after an update doesn't stop the watch yet: check the behind count first. If a second update follows, keep the watch for that stage 7 run. A `CI_PENDING` there doesn't arm another watch (see [CI Watcher](#ci-watcher)). Call `monitor_stop` only when no push or update follows, after the final report.

## Stage Prompts

`spawn_run` sessions don't keep context, so every stage prompt must include:

- the full plan, or for `blue-kc-planner` the original request and any answers so far
- the ticket key
- the repo's absolute path
- the branch name
- the latest findings (for `blue-kc-dev`, the CodeRabbit thread list from `blue-kc-ci-reviewer`)
- for `blue-kc-publisher`, the PR body file path. Name the file after the repo and the branch, with each `/` in the branch replaced by `-` (`/tmp/pr-<repo>-<branch>.md`), so two branches of one repo, such as two `BLUE-0` branches, never share a file. Delete any existing file or symlink at that path first (`rm`, never write through it), then write the file from the repo's PR template (`pull_request_template.md` or `.github/PULL_REQUEST_TEMPLATE`, if any), the stage verdicts, the coverage numbers per the steering `tests.md`, and the ticket key, with PR facts only (see the steering `public-repo.md`). The publisher has no write tool and uses `gh pr create` or `gh pr edit` with that path. Without a path it falls back to `create_pull_request`
- for `blue-kc-publisher`, the session line `KiroCrew: chat <session_key>; runs <agent>=<run id>, ...`. Build it from this chat's session key (the chat's entry in `list_sessions`) and the run ids of the stage runs so far (planner, dev, reviewer, security, test). Leave out a run whose id is unknown. The publisher's own run id isn't known before it starts, so it isn't in the line
- for `blue-kc-ci-reviewer`, the PR head SHA (the PR's `head.sha` read from GitHub)
- the PR number, if one exists (`blue-kc-publisher` also needs whether the PR is a draft, and for each of `blue-kc-reviewer`, `blue-kc-security`, and `blue-kc-test` either its verdict line (`APPROVED`, `SECURITY_PASS`, `TESTS_PASS`) or why it didn't run. For `blue-kc-security` and `blue-kc-test`, that is the skip text from the [Security Gate](#security-gate) or the [Test Gate](#test-gate), copied exactly. `blue-kc-reviewer` and `blue-kc-security` can also be skipped by the user or by the small-change path in `blue-kc-orchestrator.md`: say which. Only the Test Gate can skip `blue-kc-test`. A stage with neither a verdict line nor a skip gets `BLOCKED` from the publisher)

For a CodeRabbit round, `blue-kc-publisher` also needs the thread table (comment ID, `ADDRESSED` or `DISMISSED`, reason, and the user's approval of each dismissal), the fix commit SHAs, and the PR number. It replies only to the comment IDs in that table.

Give `blue-kc-reviewer` the original request as well as the plan, so it can check for anything missed.

Split large plans into several `blue-kc-dev` calls, and check `git log` after each one.
