# AGENTS.md — brad-agentic-files

> This repo is **public**. Anyone can read every commit, including history, author metadata, branch names, PR titles, PR descriptions, and PR comments. Re-run the agents-md skill to refresh the repo context sections; keep the Public Repository Rules.

## Public Repository Rules

Before every commit, push, or PR, check the diff, the commit message, and the PR text against these lists. If anything matches "Never publish", stop and ask the user.

### Never publish

- Secrets: tokens, API keys, passwords, private keys, cookies, `.env` contents. Use placeholders such as `<token>`.
- PHI or PII, including in examples. Use synthetic data.
- AWS account IDs, ARNs, resource IDs (VPC, subnet, security group, cluster), IP addresses, internal hostnames, or internal URLs other than `hbuco.atlassian.net`.
- Database names, connection strings, schemas, or table names from Bamboo Health applications.
- Content copied from Jira tickets, Confluence pages, Slack, or CAB tickets. Ticket keys alone are fine.
- Customer, state, or partner names, and contract details.
- Code, config, or skill content copied from private `bamboohealth` repos.
- Names, emails, or account IDs of anyone other than Brad Holland.
- Vulnerabilities, security findings, or incident details.
- Literal internal URLs or hostnames in `agents/*.json` or their sources in `agents/src/`. Agent configs must read them from env vars such as `${JENKINS_URL}`.

### Accepted (already public, don't flag or remove)

- `hbuco.atlassian.net`, the BLUE and CAB project keys, and the Jira custom field and option IDs in `steering/`
- Brad's Atlassian account ID in `steering/blue-jira.md`
- Public Bamboo Health product names (Gateway, PMP InterConnect, NarxCare, SafeScripts+, Justice Involved, Customer Connect)
- The private repo name `bamboohealth/blue-precommit-hooks` in `.pre-commit-config.yaml`
- The commit author email `bholland@bamboohealth.com`

### When unsure

Ask before committing. Deleting something after it's pushed doesn't remove it: it stays in history, in `refs/pull/*`, and in any fork or clone.

## Identity

| Field | Value |
| -- | -- |
| Repo | `brad-agentic-files` |
| Type | other (agent configuration) |
| Language | Markdown, Bash |
| Package Manager | mise (pipx and pypi backends) |
| Purpose | Kiro CLI steering files, agent configs, and skills for Brad Holland |

## Structure

```
agents/                   # Kiro agent configs, generated from agents/src/ and copied into ~/.kiro/agents
  build.sh                # builds agents/*.json from agents/src/; --check fails with a diff on drift
  src/                    # agent sources (not installed): edit these, never agents/*.json
    blue-kc*.json         # one source per agent: model, prompt, hooks, tool lists, V2 and V3 rules
    fragments/            # blocks shared byte for byte, pulled in with {"$include"} and {"$splice"}
      mcp/*.json          # one shared MCP server entry per file (atlassian, github, aws-knowledge, ...)
      resources.json      # resources globs every agent lists
      shell-git-read.json # read-only git allowedCommands (reviewer, security, test)
  blue-kc.json            # main KiroCrew agent and only delegator: ops and research, runs the pipeline with spawn_run
  blue-kc-planner.json    # KiroCrew planner: no write tool, read-only shell, never spawns; returns questions or a plan to blue-kc
  blue-kc-dev.json        # implementer: implements and commits, never publishes; atlassian, aws-knowledge, github, opentofu MCP only
  blue-kc-reviewer.json   # read-only diff review against the original task and plan
  blue-kc-security.json   # read-only security review with scanners, gated on app and infra diffs
  blue-kc-test.json       # runs tests and coverage, gated on repo tests
  blue-kc-publisher.json  # publishes branches and opens PRs (create_pull_request, update_pull_request for later edits); rebases an unpublished branch only without file overlap, update_pull_request_branch for a published one only after its push, when asked, with the reason; no write tool, limited shell, atlassian and github MCP only
  blue-kc-ci-reviewer.json  # reads GitHub, Jenkins, and Codecov results for the PR
  prompts/                # prompt files, copied into ~/.kiro/prompts
    blue-kc-pipeline.md   # blue-kc delegation pipeline, verdicts, and fix-loop rules
    blue-kc.md            # blue-kc entrypoint rules and handoff table
    blue-kc-dev.md        # blue-kc-dev workflow, origin/main base, IMPLEMENTED/BLOCKED verdict
    blue-kc-publisher.md  # blue-kc-publisher publish and PR rules, PUBLISHED/BLOCKED verdict
    blue-kc-planner.md    # blue-kc-planner rules and QUESTIONS/PLAN_READY verdict
steering/                 # Kiro steering files, copied into ~/.kiro/steering
  blue-jira.md            # BLUE Jira ticket workflow and field rules
  coderabbit.md           # CodeRabbit review threads: who finds, fixes, dismisses, and replies
  git.md                  # branch base and staying up to date with main
  public-repo.md          # check commits and PR text against a repo's Public Repository Rules
  tests.md                # test and coverage rules
skills/                   # skills installed with npx skills (not by install.sh)
  cab/SKILL.md            # CAB change ticket workflow and field rules
tests/
  agents.sh               # agent spec checks: build --check, valid JSON, identical shared MCP entries, secret:// env values
install.sh                # steering, agent, and prompt copy installer (no symlinks)
README.md                 # setup for steering, agents, env vars, skills, and dev tools
mise.toml / mise.lock     # dev tool pins
.pre-commit-config.yaml   # pre-commit hooks
.mdformat.toml            # markdown formatting
.yamlfix.toml             # YAML formatting
```

## Entry Points

| File | Purpose |
| -- | -- |
| `install.sh` | Copies `steering/*.md` into `${KIRO_STEERING_DIR:-~/.kiro/steering}`, `agents/*.json` into `${KIRO_AGENTS_DIR:-~/.kiro/agents}`, and `agents/prompts/*.md` into `${KIRO_PROMPTS_DIR:-~/.kiro/prompts}`, backs up differing files to `.bak`, replaces links from earlier versions, and removes copies of deleted files using `.brad-agentic-files.manifest` in each target dir |
| `agents/prompts/blue-kc-pipeline.md` | Delegation pipeline that `blue-kc` runs for planned work, loaded through its `resources` |
| `tests/agents.sh` | Runs `agents/build.sh --check` and the agent spec checks, printing one PASS or FAIL line each; run by a local pre-commit hook and `mise run test` |
| `agents/build.sh` | Builds `agents/*.json` from `agents/src/<agent>.json` and `agents/src/fragments/`. `--check` builds into a temp dir and exits non-zero with a diff when the committed files differ, or when an `agents/*.json` file has no source |

## Build & Run

```bash
# Install dev tools
mise install

# Enable hooks
pre-commit install

# Lint / format
pre-commit run --all-files

# Agent spec tests (also run by pre-commit)
tests/agents.sh
mise run test

# Rebuild agents/*.json after editing agents/src/ (commit both)
agents/build.sh
agents/build.sh --check

# Install steering files and agent configs
./install.sh

# Install / update skills
npx skills add bholland-bh/brad-agentic-files --global --skill '*' --agent kiro-cli
npx skills update
```

## Configuration

| File | Controls |
| -- | -- |
| `.pre-commit-config.yaml` | `mise-lock` (blue-precommit-hooks 1.1.0), `trailing-whitespace`, `end-of-file-fixer`, `yamlfix` 1.19.1, `mdformat` 1.0.0, and a local `agents-test` hook that runs `tests/agents.sh` on changes under `agents/` or `tests/` |
| `.mdformat.toml` | No line wrapping, numbered lists, LF endings, GFM, alerts, frontmatter, footnotes, compact tables |
| `.yamlfix.toml` | Block-style sequences, line length 9999, single blank lines |
| `mise.toml` / `mise.lock` | mdformat 1.0.0, yamlfix 1.19.1, yamllint 1.38.0; `test` task runs `tests/agents.sh` |
| `.gitignore` | JetBrains, macOS, and VS Code files |
| `agents/src/` | Agent sources and shared fragments that `agents/build.sh` turns into `agents/*.json` |
| `agents/*.json` | Generated Kiro agent configs, committed; MCP URLs and credentials come from the env vars listed in `README.md` |

## External Dependencies

| Service/Library | Usage |
| -- | -- |
| Kiro CLI | Loads steering files, agent configs, and skills |
| `npx skills` | Installs skills from this repo |
| mise | Installs dev tools |
| jq 1.6 or later | Runs `agents/build.sh` (tested with 1.8.1; not managed by mise) |
| pre-commit | Runs formatters and lint hooks |
| Jenkins | Enforces mdformat per `README.md` (no Jenkinsfile in this repo) |

## Conventions

| Area | Convention |
| -- | -- |
| Branches | `BLUE-0-short-description` |
| Commits / PR titles | `BLUE-0: short description` |
| Merging | PRs are squash-merged into `main` |
| Markdown | `mdformat`, no line wrapping, GFM tables |
| YAML | `yamlfix` |
| Testing | `tests/agents.sh` (plain bash, runs in pre-commit); no coverage checks |

## Gotchas

- `install.sh` copies files and must not create symlinks. KiroCrew refuses a symlinked agent spec (`kirocrew doctor`: "default custom agent has no installed spec"), and `kiro-cli chat --v3` skips symlinked steering files (kirodotdev/Kiro#9787). Re-run `./install.sh` after every change here, and edit this repo, never the copies in `~/.kiro`.
- `agents/*.json` are generated. Edit `agents/src/<agent>.json` or a fragment in `agents/src/fragments/`, run `agents/build.sh`, and commit the sources and `agents/*.json` together. A hand edit to `agents/*.json` makes `agents/build.sh --check` fail. Don't put anything named `*.json` directly in `agents/` without a source: `install.sh` copies `agents/*.json` (not subdirectories), and the build rejects a spec with no source.
- The `mise-lock` hook comes from the private `bamboohealth/blue-precommit-hooks` repo, so `pre-commit` fails for anyone without access.
- The `exclude: ^(\.md)$` on the whitespace hooks matches only a file named `.md`, so those hooks still run on markdown files.
- Skills live in `skills/<name>/SKILL.md` (now `skills/cab`) and are installed by the `README.md` skills command, not by `install.sh`. Every `SKILL.md` must pass the Public Repository Rules before it is committed.
- `/mcp add`, `/mcp remove`, and Kiro upgrades write to the active agent file, which is a copy of the file in `agents/`. Copy useful changes back into `agents/src/` (the agent's source, or the shared fragment for a shared MCP entry) and run `agents/build.sh` before the next `./install.sh` overwrites them, then review `git diff` for literal hostnames and tokens before committing.
- Kiro expands `${VAR}` only in MCP `env` and `headers` values, not in `url` or `args`. That's why ScaleOps runs through an `sh -c` wrapper around `mcp-remote`.
- The `atlassian`, `github`, and `aws-knowledge` MCP entries must stay byte-identical in every agent that lists them (`blue-kc-test` has no MCP servers). Each lives once in `agents/src/fragments/mcp/`, and agent sources pull it in with `{"$include": "mcp/<server>"}`. KiroCrew refuses to run an agent as an in-chat helper when its entry differs from the copy the chat's agent loads. For `atlassian`, `mcp-remote` also starts one process per distinct arg set, and all of them share one token store and callback port, so a differing entry causes a second sign-in prompt. The `github` entry includes the `X-MCP-Features: mcp_apps_disable_form_deferral` header, which must stay identical too. The entries use the full scopes and toolsets, so read-only limits come from each agent's tool allowlist and prompt (named `@github/<tool>` and `github/<tool>` entries, never an `@github` or `github/*` allow in a read-only agent, plus a V3 `github/*` deny that excludes the named tools), not from OAuth scopes or server headers. Check with `jq -c '.mcpServers.atlassian // empty' agents/blue-kc*.json | sort | uniq -c`, and the same for `.mcpServers.github` and `.mcpServers["aws-knowledge"]`. Each should print one line. `tests/agents.sh` runs this check too.
- Kiro doesn't reload a change that only touches an agent's `resources` files in a running session. Restart the session after editing `agents/prompts/blue-kc-pipeline.md`.
- The pipeline lives only in `agents/prompts/blue-kc-pipeline.md`, which only `blue-kc` lists in `resources`. Don't move it into `steering/`: every agent loads `~/.kiro/steering/**/*.md`, so the stage agents would pick it up too.
- Every agent file carries both V2 `toolsSettings` (read by Kiro CLI V2 and KiroCrew's gate) and V3 `permissions.rules`. Change both together. The exceptions are the deny rules on `github/actions_run_trigger` and the `github/update_*_alert` tools in `blue-kc.json` and `blue-kc-dev.json`, and the push and PR denies in `blue-kc-dev.json`: shell `git push`, `gh pr create`, and `gh pr merge`, and the GitHub tools `create_pull_request`, `push_files`, `create_or_update_file`, `delete_file`, `create_branch`, `merge_pull_request`, `update_pull_request`, `update_pull_request_branch`, `create_repository`, and `fork_repository`. They exist only in V3 `permissions.rules`, because V2 `allowedTools` `["*","@*"]` can't exclude single tools, and a `disabledTools` key is deliberately not used because it would make the `github` entry differ again. `blue-kc`'s denies also reach every spawned run, because V3 checks a sub-agent's tool calls against the parent's rules. KiroCrew enforces shell limits only through `denyByDefault: true` plus `allowedCommands`, so write one command per entry. Check with `kiro-cli agent upgrade <copy of agents/> --dry-run`, never against `agents/` or `~/.kiro/agents`.
- The `blue-kc-dev` V3 denies block the direct `git push`, `gh pr create`, and `gh pr merge` commands and the listed GitHub write tools. They are not a complete lock. Known gaps: `git -C <path> push` (the shell denies match the command text), `sh -c` wrappers, `gh api` writes, and `gh pr edit`. The GitHub tools that write issues, comments, and reviews aren't denied either. Under V2 and KiroCrew's gate, which ignore V3 rules, only the `blue-kc-dev` prompt stops it from pushing.
- `blue-kc-publisher` opens a PR with the GitHub MCP `create_pull_request` and uses `update_pull_request` only for later edits. It has no `gh pr create` form, so no `--body-file` or `-F` flag can read a local file into a public PR body. By default the GitHub MCP Apps feature makes `create_pull_request`, `update_pull_request`, and `issue_write` open an interactive form instead of acting (form deferral), so an unattended agent never creates the PR. The shared `github` entry sends the header `X-MCP-Features: mcp_apps_disable_form_deferral` (see [github-mcp-server PR #2921](https://github.com/github/github-mcp-server/pull/2921)), which makes them execute directly. The hosted server honoring the header is unverified until a first run. If `create_pull_request` returns a form, the prompt stops with `BLOCKED` and names the header. Its V3 `atlassian/*` deny excludes the 11 atlassian tools it names. `blue-kc-reviewer` and `blue-kc-security` do the same with nine read-only atlassian tools (no create, edit, transition, update, `executeWrite`, or `executeDestructive` tool), never `@atlassian` or `atlassian/*` as an allow. The publisher's only rebase commands are the exact strings `git rebase -S origin/main` and `git rebase --abort` (V2 and V3, no extra arguments), and its GitHub write tools are `create_pull_request`, `update_pull_request`, `update_pull_request_branch`, `add_issue_comment`, and `add_reply_to_pull_request_comment` (CodeRabbit thread replies, see `steering/coderabbit.md`). The prompt rebases an unpublished branch only when `git diff --name-only origin/main...HEAD` and `git diff --name-only HEAD...origin/main` share no file, and returns `BLOCKED` on an overlap, a conflict, or a signing failure. For a published branch it never rebases, and uses `update_pull_request_branch` (a merge commit on the remote branch only) just when its prompt asks for it and gives the reason: the branch is behind `main` and a rebase would need a force-push. A published branch is never left behind `main`, and `blue-kc` triggers the update, which runs only in a publisher run after its push (`git log origin/<branch>..HEAD` must print nothing), at most twice per PR, with a merge-conflict `BLOCKED` going to the user. The preference is a linear history. Its `git rev-parse` rule allows only `git rev-parse HEAD`, `git rev-parse --short HEAD`, and `git rev-parse --verify --quiet origin/BLUE-<n>-<name>`, which the prompt uses to confirm a branch is unpublished before it rebases. `blue-kc-dev` keeps its V3 deny on `update_pull_request_branch`, and no `blue-kc-dev` deny blocks `git rebase`, `git fetch`, or `git merge --ff-only`. It runs the last two at the start of a fix round on a published branch, because the update adds a commit to the remote branch only. Rebase signing needs the gpg agent reachable from the publisher's shell, unverified until a first run. The publisher can still put a local file into public GitHub text: `add_issue_comment`, `add_reply_to_pull_request_comment`, `create_pull_request`, and `update_pull_request` publish any text they are given, and it has the `read`, `grep`, and `glob` tools, so its prompt must never read or quote files outside the repo and must put only PR facts in GitHub text.
- V3 shell, web, and MCP patterns treat `*` as the only wildcard: the [Kiro permissions docs](https://kiro.dev/docs/permissions) say `**`, `?`, and character classes aren't supported there. So `?` and `[` are literal characters in these rules, and the publisher's `*?*` and `*[*` denies block commands that contain them. V3 can't deny a literal `*`, because the docs describe no escape syntax. That gap is small. The shell turns a `*` into file names from the working directory, the allow patterns keep the `BLUE-<n>` prefix fixed, and the V2 regexes exclude `*`, `?`, and `[`, so they are the real gate. V3 also can't require a character after the `BLUE-<n>` prefix, so it accepts a few head names that V2 rejects, such as `BLUE-0` alone. They still start with the prefix. After `./install.sh`, smoke test the publisher once (`git status`, then `gh pr list`) to confirm the V3 rules don't block every command. This is unverified offline.
- `blue-kc-reviewer` may run the CodeRabbit CLI (`coderabbit review --agent`, `coderabbit auth status`), which uploads the diff to CodeRabbit, including another repo's diff through `--dir`. Its V2 regex allows only a fixed set of review flags, so `--config`, `-c`, and `--api-key` (which would upload a local file or pass a key) don't match. V3 can't whitelist flags, so a V3 deny on `*--config*`, `* -c*`, and `*--api-key*` backs it up. Login and logout aren't allowed.
- KiroCrew keeps its own generated copies of agent specs in `~/.kiro/crew/mcp-gateway/agents/` and appears to regenerate them at startup (unconfirmed). Restart KiroCrew after changing agents.
