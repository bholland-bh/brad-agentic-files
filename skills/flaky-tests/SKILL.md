---
name: flaky-tests
description: Find flaky and always-failing tests from Codecov test analytics, group them by application, and draft one Jira ticket per application. Use for the weekly flaky test report, or when the user asks which tests are flaky, which tests always fail, or to triage CI reliability.
---

# Flaky Tests

Finds flaky and always-failing tests from the Codecov test analytics REST API and turns them into a report with one ticket draft per application (repository). The report is read-only. It never creates tickets, branches, or PRs.

## Run the script

```shell
/usr/bin/python3 ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner <owner> --days 14 --top 10 --format json
```

- It uses only the Python standard library and runs on the system `/usr/bin/python3` (3.9). Unattended runs trust only the system directories, which is why the path is spelled out.
- It reads `CODECOV_API_TOKEN` from the environment and never prints it. Without the variable it exits with code 2. A `secret://` vault reference doesn't work here, because the vault resolves only in an MCP server's `env`.
- It follows `next` page URLs only when the host is `api.codecov.io`, so the token is never sent anywhere else.
- Smoke test without printing anything sensitive: `--check-auth --owner <owner>` prints `auth ok` or `auth failed: HTTP <code>`.

| Option | Default | Meaning |
| -- | -- | -- |
| `--owner` | required | GitHub owner in Codecov |
| `--repos a,b` | discover | Repos to scan. Without it, the script scans the active repos that have a failure inside the window |
| `--days` | 14 | Look-back window |
| `--max-commits` | 100 | Newest failing commits per repo whose passes are fetched. The `truncated` flag shows when more existed |
| `--min-always-fail` | 3 | Distinct failing commits needed to call a test always failing |
| `--top` | 10 | Flaky candidates returned across repos |
| `--format` | `json` | `json` or `markdown` (a human dry run) |
| `--check-auth` | off | One request, prints the auth result |

Exit codes: 0 success (including nothing found), 2 usage error or missing token, 3 API error (the message has the HTTP status and path only).

## How a test is classified

The API has no date filter, but rows come newest first, so the script pages until a row is older than the window. It fetches failures (`outcome=failure` and `outcome=error`), keeps the newest `--max-commits` failing commits, and fetches the passes for those commits only.

- **Flaky, primary signal:** one commit has both a failing upload and a passing upload for the test. The code is the same, so the code didn't cause the difference.
- **Flaky, secondary signal:** on one branch, ordered by time, the outcome changes at least twice (fail, pass, fail or pass, fail, pass). One change is more likely a real break and a fix. Confirm with `list_commits` (`path` set to the test file) that the file didn't change between the first and last commit. If it did, treat the test as insufficient evidence.
- **Always failing:** no pass on any checked commit and failures on at least `--min-always-fail` distinct commits.
- **Insufficient evidence:** anything else. Only counts are reported.

The score is 2 for each commit with both outcomes, plus the outcome changes on branches, plus the number of distinct branches with a failure. Ties go to the newest failure. The secondary signal only sees commits that had some failure, so it undercounts.

Failure messages are reduced to a signature: the first non-empty line with UUIDs, timestamps, hex values, temp paths, `#<Class:...>` and digit runs replaced by placeholders, cut to 200 characters. Put only signatures in ticket drafts, because failure messages can contain fixture data.

## JSON output

Top-level keys: `generated_at`, `owner`, `window_days`, `since`, `repos`, `skipped_repos`, `flaky`, `always_failing`.

- `repos[]`: `repo`, `failures_in_window`, `commits_with_failures`, `commits_checked`, `truncated`, `insufficient_evidence`.
- `flaky[]`: `repo`, `test_id`, `name`, `classname`, `filename`, `testsuites`, `score`, `distinct_commits`, `distinct_branches`, `last_failure`, `same_commit_flips[]`, `intermittent[]`, `signatures[]`.
- `always_failing[]`: `repo`, `test_id`, `name`, `filename`, `failed_commits`, `first_seen`, `last_seen`, `signature`.

## Triage a candidate

1. Read the test file (`get_file_contents`).
2. Pick one cause from [references/causes.md](references/causes.md), and quote the signature or `file:line` that supports it. Use `unknown` when nothing supports a cause.
3. For a signature that points to infrastructure, read the matching Jenkins build output if you can find it.
4. Give resolution steps, how to verify, and a done condition: no fail and pass on the same commit for 14 days.

## Report: one ticket per application

Group the candidates by repository. For each repository with candidates, draft ONE ticket, never one per test:

- Summary naming the application.
- Work type `Bug`, or `Task` when every item is infrastructure or CI work.
- Product from the steering `blue-jira.md`, defaulting to Gateway.
- Description: a checklist with one item per flaky or always-failing test, holding the evidence, signature, likely cause, resolution steps, and done condition.
- Number the tickets per repository.

Before proposing a new ticket, search Jira for an open ticket for that application with flaky-test work (`project = BLUE AND status NOT IN (Done, Closed, Rejected) AND text ~ "<application>" AND text ~ "flaky"`). If one exists, propose adding the items to it.

End with `FLAKY_REPORT_READY`, `NO_FLAKES_FOUND`, or `FLAKY_REPORT_FAILED`.

## Fix convention

The bot never opens fix PRs or branches by itself. When the user later asks to fix a ticket's tests, `blue-kc` runs the normal pipeline with this convention:

- ONE branch per ticket, named `<TICKET>-short-description`, created from `origin/main` as the steering `git.md` says.
- Several flaky-test fixes on that branch, with ONE SEPARATE COMMIT PER TEST FIX. The commit message names the test fix. Don't squash them together.

## Public repository

This skill lives in a public repo. Use `<owner>` and `<repo>` placeholders and synthetic test names such as `spec/models/widget_spec.rb`. Never commit real repo names, test names, failure messages, or internal URLs.

## After a change here

Skill changes reach `~/.agents/skills` only after the PR merges and the user runs `npx skills update`.
