# Release table

The release table says which releases are new for each repo. The priority agent builds it in its `release-table` mode and returns it in its report, and the orchestrator stores it as the `releases:` block of the priority queue artifact. The priority agent writes nothing. The triage, investigator, and verifier runs get the block from the orchestrator. All IDs and paths come from [config/blue-triage.json](../../blue-support-triage/config/blue-triage.json).

## When it is rebuilt

- When the artifact has no `releases:` block, or the block is older than 24 hours.
- On the first priority run after 06:00.
- When the one folder listing per run shows a new deploy list file for a version that was on the fallback. A classify run makes that listing, so the rebuild happens on the next run.

The calendar holds only versions whose PROD date has passed, so a release that goes to PROD shifts the windows only at the next rebuild: the first run after 06:00, or when the table is older than 24 hours. That delay is accepted.

## Sources, in order of authority

| Fact | Primary source | Fallback | Never used |
| -- | -- | -- | -- |
| Which repos deployed in version `v` | The deploy list file `<deploy_list_dir>/<v>.txt` in `release_management.repo` on `release_management.ref`, read with `ref` set to exactly that value (for example `ref: main`, never `refs/heads/...`) (a JSON array of repo names) | Jira `fixVersion = "<v>"` components, with the deploy evidence `jira-fixversion` | The `.md` instruction files, worksheets, and Confluence page bodies |
| PROD date of `v` | The `searchConfluence` excerpt with `ancestor = <folder id>` for each of `release_notes.folder_ids`, header PROD Deploy | The Jira BLUE version `releaseDate` from the `fixVersions` field, marked `date: jira` (only for a deploy list file with no calendar row, see Gaps) | Confluence page bodies |
| Code in `v` for a repo | The `release/<v>` branch and its newest hotfix `release/<v>-NN` (`list_branches`) | PRs merged to `main` in the window, for repos with no `release/*` branches | Tags and GitHub releases |

## Algorithm

1. **Cutoff.** The cutoff is today minus `lookback_days`. Nothing older is read.
2. **Calendar.** Run one `searchConfluence` per folder ID.
   - Parse each title as a version, and read the PREP and PROD dates from the excerpt.
   - Keep the versions whose PROD date lies between the cutoff and today.
   - If the excerpt holds another deploy date in its first lines, flag the version `date-note` and keep the header date.
3. **Deploy lists.**
   - One `get_file_contents` call on `deploy_list_dir` returns the file names and blob SHAs. Keep the names that match `deploy_list_file_pattern` and whose version has a calendar row, or gets a Jira date in step 4.
   - Read each kept file with `get_file_contents`.
   - A file that doesn't parse as a JSON array of strings is a warning, and that version uses the fallback.
4. **Gaps.**
   - A dated version with no deploy list file uses the fallback: one JQL query `fixVersion = "<v>"` with the fields `components` and `fixVersions`, and the deploy evidence `jira-fixversion`.
   - Deploy list files whose version has no calendar row get their date from ONE JQL query per run, `fixVersion in (<versions>)` with the field `fixVersions`, for at most 10 versions (the newest version names first). The skipped versions get one warning. A version whose `releaseDate` lies between the cutoff and today is kept with `date: jira`. A version with no `releaseDate` is dropped with a warning, and one outside the lookback is dropped.
   - A version found in neither source is dropped with a warning.
5. **Per repo** (every repo in any deploy list, plus the `product_repos` values):
   - Take the versions that name the repo, newest PROD date first.
   - The window is the newest `window` (2) versions.
   - The base is the third version when it lies within the lookback. Otherwise the base is `cutoff`.
   - A repo with fewer than 2 versions gets the ones it has. A repo with none gets `no-release-in-window`.

## Rows

Calendar rows:

```text
version | prep | prod | page_id | date (notes|jira) | deploy (release-list|jira-fixversion) | blob_sha | flags
```

Repo rows:

```text
repo | window: [version, prod]... | base: version or cutoff | flags
```

The table ends with a `warnings:` list. Person and customer names never appear in it.

## Flags

The priority agent has no branch tools, so on repo rows it sets only `date-note` and `no-release-in-window`. The investigator sets `branch-missing` and `branch-only` in its NEW algorithm, from `list_branches`.

| Flag | Meaning |
| -- | -- |
| `date-note` | The release notes excerpt holds a second deploy date. The header date is kept |
| `branch-missing` | A deploy-list version has no `release/<v>` branch in a repo that has other `release/*` branches |
| `branch-only` | A `release/<v>` branch exists, but no deploy list or fixVersion names the repo for `v`. It doesn't count as a deploy |
| `deploy unconfirmed` | Not a row flag: the investigator adds it to a `new=yes` result whose deploy evidence is `jira-fixversion`, the only name for the Jira fallback evidence |
| `no-release-in-window` | No version in the lookback names the repo |

## The NEW algorithm

For each implicated repo that has window rows:

1. Run `list_branches` (paged) and keep the names that match `branch_pattern`. For each window version, use `release/<v>` or its newest `-NN` hotfix.
2. A deploy-list version with no branch, in a repo that has other `release/*` branches, gets `branch-missing`.
3. The base SHA is the head of `release/<base>`, and its date comes from `get_commit`. When the base is `cutoff`, use the cutoff date.
4. Run `list_commits` with `sha` set to the newest window branch, `path` set to the implicated file, and `since` set to the base date. A returned commit that isn't the base SHA makes the repo NEW. Cite the commit SHA, its version, the PROD date, and the deploy evidence.
5. For a repo with no `release/*` branches (config and GitOps repos in a deploy list), use the PRs merged to `main` after the base PROD date (or the cutoff) and on or before the newest window PROD date.

## The `new` value

- `new=yes` when any implicated repo is NEW with `release-list` evidence, or with `jira-fixversion` evidence plus an existing `release/<v>` branch (flagged `deploy unconfirmed`).
- `new=no` when code was implicated and nothing changed in any window version.
- `new=unknown` otherwise, with one of these reasons: no code implicated, `no-release-in-window`, `branch-missing`, or a fallback version with no branch.

## Nonprod cross-check

The nonprod Grafana metric `app_version_total` can confirm that a `release/<version>` branch is actually running in nonprod. It is reported as evidence `nonprod-running` next to the deploy-list evidence. It never changes the `new` value, never adds a deploy-list row, and never proves a production deploy. The priority agent has no Grafana tools: the investigator runs the check and reports it in its triage output, which the orchestrator stores with the triage comment or report. The priority agent can read it only from a later run's triage result, or not at all when no triage ran. The queries and rules are in [deployed-versions.md](../../blue-support-triage/references/deployed-versions.md).

## Hard rules

- A branch alone never proves a deploy.
- Never read the `.md` instruction files in the release management repo, a Confluence page body, or a local clone of either.
- Copy only repo names, versions, dates, and SHA values from release material. It also holds account names, cluster contexts, bucket names, and commands: never copy those into the table, a report, or a comment.
