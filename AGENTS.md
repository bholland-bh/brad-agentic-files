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
- Names, emails, or account IDs of anyone other than Brad Holland, except the account IDs allowed under Accepted.
- The mapping from an alias to a real person or customer, anywhere in the repo or its history.
- A customer criterion that names or uniquely describes one customer.
- Vulnerabilities, security findings, or incident details.
- Literal internal URLs or hostnames in `agents/*.json` or their sources in `agents/src/`. Agent configs must read them from env vars such as `${JENKINS_URL}`.

### Accepted (already public, don't flag or remove)

- `hbuco.atlassian.net`, the BLUE and CAB project keys, and the Jira custom field and option IDs in `steering/`
- Brad's Atlassian account ID in `steering/blue-jira.md`
- Public Bamboo Health product names (Gateway, PMP InterConnect, NarxCare, SafeScripts+, Justice Involved, Customer Connect)
- The private repo name `bamboohealth/blue-precommit-hooks` in `.pre-commit-config.yaml`
- The commit author email `bholland@bamboohealth.com`
- Confluence page and folder IDs on `hbuco.atlassian.net`, Jira group names, and Jira field, option, and label IDs, in `steering/` and in `skills/blue-support-triage/config/`.
- Jira account IDs in `skills/blue-support-triage/config/blue-triage.json`, each paired only with a synthetic alias (`<Role> <Letter>`, for example `Lead A`) and a role, never with a name, email, initials, or job title.
- Names of `bamboohealth` repos that the BLUE team owns, in `skills/blue-support-triage/config/blue-triage.json`.
- The AWS profile names already in `README.md`, and the one nonprod QA kube context in `regression_env.context` of `skills/blue-support-triage/config/blue-triage.json`. Never a prod context.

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
crons/                    # KiroCrew script crons, copied into ~/.kiro/crew/crons by install.sh
  ci_watch.py             # no-LLM cron: checks one PR head with gh every 5 minutes, ends with one message to the chat that armed it
agents/                   # Kiro agent configs, generated from agents/src/ and copied into ~/.kiro/agents
  build.sh                # builds agents/*.json from agents/src/; --check fails with a diff on drift
  src/                    # agent sources (not installed): edit these, never agents/*.json
    blue*.json            # one source per agent (blue, blue-planner, blue-kc*): model, prompt, hooks, tool lists, V2 and V3 rules
    fragments/            # blocks shared byte for byte, pulled in with {"$include"} and {"$splice"}
      mcp/*.json          # one shared MCP server entry per file (atlassian, github, aws-knowledge, ...)
      resources.json      # resources globs every agent lists
      shell-git-read.json # read-only git allowedCommands (planner, reviewer, security, test): diff, log, and show take no --output or metacharacter, log and show take no --show-signature or %, branch takes only read forms
      shell-git-read-v3-deny.json # the V3 deny globs for the same forms (planner, reviewer, security, test)
      shell-metachar-v3-deny.json # the V3 deny globs for the shell metacharacters that the planner, reviewer, security, and test agents refuse in arguments
      secret-paths.json   # secret-holding V2 read deniedPaths (flaky triage, renovate triage, release review, support triage, investigator, verifier)
  blue.json               # plain Kiro CLI agent (not KiroCrew): full access by the user's decision, no deny rules, works with the user directly, no crew block, never delegates
  blue-planner.json       # plain Kiro CLI planner (not KiroCrew): read-only, talks to the user, hands an approved plan to blue; shares no lists with blue-kc-planner
  blue-kc-orchestrator.json            # main KiroCrew agent and only delegator: ops and research, runs the pipeline with spawn_run
  blue-kc-planner.json    # KiroCrew planner: no write tool, read-only shell, named read-only Atlassian, Slack, and ScaleOps tools, never spawns; returns questions or a plan to blue-kc-orchestrator
  blue-kc-dev.json        # implementer: finds and runs the repo's linters and pre-checks, commits, never publishes
  blue-kc-reviewer.json   # read-only diff review against the original task and plan
  blue-kc-security.json   # read-only security review with scanners, gated on app and infra diffs
  blue-kc-test.json       # runs tests, coverage, and test asset compile, gated on repo tests; no linters (blue-kc-dev finds and runs those)
  blue-kc-publisher.json  # publishes branches and opens PRs; no write tool, limited shell, atlassian and github MCP only (see docs/agent-design.md)
  blue-kc-ci-reviewer.json  # reads GitHub, Jenkins, and Codecov results for the PR
  blue-kc-flaky-triage.json # weekly read-only flaky test triage; its only shell command is the flaky-tests script; drafts one ticket per application
  blue-kc-renovate-triage.json # read-only stale Renovate PR triage; no shell and no write tool; reads only its skill folder; drafts one ticket per root cause
  blue-kc-release-review.json # read-only pre- and post-release review research; fixed read-only shell forms; read allow list; writes only `drafts/`, `manifest.txt`, and `deployed.tsv` under /tmp/BLUE-*/
  blue-kc-support-triage.json # read-only BLUE Support triage; no shell, no write tool; atlassian read tools only
  blue-kc-support-investigator.json # read-only investigation of one ticket per run; shell only `kubectl --context <ctx> -n <ns> get`
  blue-kc-triage-verifier.json # read-only check of every triage and priority draft before any Jira write; no shell, no write tool
  blue-kc-priority.json   # read-only BLUE priority queue (classify or release-table); no shell, no write tool; `blue-kc-orchestrator` stores its report
  blue-kc-sre-investigator.json # read-only investigation of one Grafana alert per run; no shell, no write tool; reads only the sumo skill folder; `blue-kc-orchestrator` does every Slack post and Jira write
  prompts/                # prompt files, copied into ~/.kiro/prompts
    blue-kc-pipeline.md   # blue-kc-orchestrator delegation pipeline, verdicts, and fix-loop rules
    blue-kc-orchestrator.md            # blue-kc-orchestrator entrypoint rules and handoff table
    blue-kc-dev.md        # blue-kc-dev workflow, origin/main base, IMPLEMENTED/BLOCKED verdict
    blue-kc-publisher.md  # blue-kc-publisher publish and PR rules, PUBLISHED/BLOCKED verdict
    blue-kc-planner.md    # blue-kc-planner rules and QUESTIONS/PLAN_READY verdict
    blue-planner.md       # blue-planner steps and the gh mise skip rule (plain Kiro CLI agent, no verdict line)
    blue-kc-test.md       # blue-kc-test steps, TESTS_PASS/TESTS_FAIL verdict
    blue-kc-reviewer.md   # blue-kc-reviewer steps, test quality and mutation check review, APPROVED/NEEDS_CHANGES verdict
    blue-kc-security.md   # blue-kc-security steps, the Maven dependency check and its allowlist, SECURITY_PASS/SECURITY_FINDINGS verdict
    blue-kc-ci-reviewer.md # blue-kc-ci-reviewer steps, CodeRabbit thread rules, CI_PASS/CI_FAIL/CI_PENDING verdict
    blue-kc-flaky-triage.md # blue-kc-flaky-triage steps and report format
    blue-kc-renovate-triage.md # blue-kc-renovate-triage steps and report format
    blue-kc-release-review.md # blue-kc-release-review inputs, gates, command forms, and RELEASE_REVIEW_* verdict
    blue-kc-support-triage.md # blue-kc-support-triage inputs, steps, report, SUPPORT_TRIAGE_* and NO_UNTRIAGED_TICKETS verdicts
    blue-kc-support-investigator.md # blue-kc-support-investigator inputs, cluster forms, new value, drafts, INVESTIGATION_* verdict
    blue-kc-triage-verifier.md # blue-kc-triage-verifier checks, item table, TRIAGE_VERIFIED/TRIAGE_REJECTED/VERIFY_FAILED verdict, and the priority mode with PRIORITY_VERIFIED/PRIORITY_REJECTED
    blue-kc-priority.md   # blue-kc-priority inputs, classify and release-table steps, report, PRIORITY_REPORT_READY/PRIORITY_REPORT_FAILED verdict
    blue-kc-sre-investigator.md # blue-kc-sre-investigator inputs, steps, report, ALERT_INVESTIGATION_READY/ALERT_INVESTIGATION_FAILED verdict
docs/
  agent-flow.md           # flow charts of the blue-kc-orchestrator pipeline and the support, priority, and SRE alert flows
  agent-design.md         # why the specs are built this way: V2 and V3 rules, shared MCP entries, publisher rules
  overview.md             # overview tables of the agents, steering files, and skills, for demos
steering/                 # Kiro steering files, copied into ~/.kiro/steering
  blue-jira.md            # BLUE Jira ticket workflow and field rules, Jira comment lines, and the SRE alert marker
  coderabbit.md           # CodeRabbit review threads: who finds, fixes, dismisses, and replies
  english-only.md         # all replies and interactions MUST be in English
  git.md                  # branch base and staying up to date with main
  github-rate-limits.md   # GitHub primary and secondary rate limits: check once, batch reads, serial writes, retry and stop rules
  public-repo.md          # check commits and PR text against a repo's Public Repository Rules
  tests.md                # test and coverage rules
  ticket-links.md         # Jira keys are written as hyperlinks in Slack (Thinking blocks too) and Jira text
skills/                   # skills installed with npx skills (not by install.sh)
  cab/SKILL.md            # CAB change ticket workflow and field rules
  flaky-tests/            # flaky test triage skill
    SKILL.md              # script usage, flake definition, report format, fix convention
    scripts/flaky_tests.py  # stdlib-only script with PEP 723 metadata (Python 3.12 or later, run with `uv run --no-config --script`) that reads Codecov test analytics
    references/causes.md  # cause categories and resolution steps
  blue-support-triage/    # BLUE Support ticket triage procedure (read-only, proposes actions)
    SKILL.md              # candidate query, requirements and extracts checks (pages read live), patient data and customer rules, links, investigation outcomes, Bug draft, marker line
    config/blue-triage.json # anonymized config, schema v2: page, folder, field, option, and label IDs, group names, aliased people with account IDs, customer classes, release management repo, regression environment, limits
    references/config.md  # config schema, the anonymized rules, and the yearly folder ID step
    references/report.md  # triage report format, numbered actions, and verdict names
    references/deployed-versions.md # nonprod app_version_total metric: labels, branch forms, queries, and how the investigator uses it
  blue-priority/          # BLUE priority queue procedure (agents read only; the orchestrator sets the Jira priority of verified rows)
    SKILL.md              # scope JQL, eight buckets, customer counting, incremental runs, artifact output, verdict names
    references/release-table.md # release table sources, algorithm, flags, NEW algorithm, and hard rules
tests/
  test_ci_watch.py        # unittest tests for crons/ci_watch.py (stub kiro_crew.cron_script, fake gh, no network)
  test_flaky_tests.py     # unittest tests for the flaky-tests script (synthetic rows, fake HTTP opener, no network)
  agents.sh               # agent spec checks, one PASS or FAIL line per check (read the output for the exact names):
                          #   build --check, valid JSON, identical shared MCP entries, secret:// env values, exact version pin on every MCP package
                          #   V2 and V3 shell rule parity, the 1024-character V2 limit, exact command forms per agent, scanner flag checks (security agent)
                          #   read-only limits per agent family (blue-planner, blue-kc-planner, the triage agents, release review, priority)
                          #   public-data shape check on the triage skills and config, config schema v2, release patterns
                          #   prompt size and verdict names, CI watch wiring, no system Python, SRE limits equal the README example
                          #   safety rules: one phrase check per rule (Patient A, log limits, untrusted data, key checks, approvals, priority scope), no fixtures
                          #   env overrides: TRIAGE_CONFIG, TRIAGE_SKILL_DIRS, STEERING_DIR, PROMPT_DIR, DOCS_DIR, CRON_DIR, INSTALL_SCRIPT, README_FILE,
                          #   AGENT_SRC_DIR, BLUE_SPEC, MISE_TOML, PRECOMMIT_CONFIG, PYTHON_VERSION_FILE
                          #   SRE alert investigator: no shell, shared grafana and sumo entries, no Slack ID or host shape
install.sh                # steering, agent, and prompt copy installer (no symlinks)
README.md                 # setup for steering, agents, env vars, skills, and dev tools
mise.toml / mise.lock     # dev tool pins, the uv and Python settings, and the unit and test tasks
.python-version           # the repo's Python (3.12), read by mise and uv
.mise/locks/              # per-tool lock files (pyproject.toml and uv.lock) for the pipx tools, generated with mise.lock by the mise-lock hook; commit them with mise.lock, never edit them by hand
.pre-commit-config.yaml   # pre-commit hooks
.mdformat.toml            # markdown formatting
.yamlfix.toml             # YAML formatting
```

## Entry Points

| File | Purpose |
| -- | -- |
| `install.sh` | Copies `steering/*.md` into `${KIRO_STEERING_DIR:-~/.kiro/steering}`, `agents/*.json` into `${KIRO_AGENTS_DIR:-~/.kiro/agents}`, `agents/prompts/*.md` into `${KIRO_PROMPTS_DIR:-~/.kiro/prompts}`, and `crons/*.py` into `${KIROCREW_CRONS_DIR:-~/.kiro/crew/crons}`, backs up differing files to `.bak`, replaces links from earlier versions, and removes copies of deleted files using `.brad-agentic-files.manifest` in each target dir |
| `agents/src/blue.json`, `agents/src/blue-planner.json` | Plain Kiro CLI agents for use outside KiroCrew. `blue-planner` plans with the user, then the user switches to `blue` to implement; set `blue` as the default with `kiro-cli settings --global chat.defaultAgent blue` |
| `agents/prompts/blue-kc-pipeline.md` | Delegation pipeline that `blue-kc-orchestrator` runs for planned work, loaded through its `resources` |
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
| `.pre-commit-config.yaml` | `mise-lock` (blue-precommit-hooks 1.1.0), `trailing-whitespace`, `end-of-file-fixer`, `yamlfix` 1.19.1, `mdformat` 1.0.0, a local `agents-test` hook that runs `tests/agents.sh` on changes under `agents/`, `tests/`, `crons/`, `docs/`, `steering/`, `skills/blue-support-triage/`, or `skills/blue-priority/`, or to `install.sh`, `mise.toml`, `.pre-commit-config.yaml`, or `.python-version` (the files the system-Python check reads), and a local `flaky-tests-unit` hook (named `python unit tests`) that runs `mise run unit` on changes under `skills/flaky-tests/`, `crons/`, or `tests/`, or to `mise.toml` or `.python-version` |
| `.mdformat.toml` | No line wrapping, numbered lists, LF endings, GFM, alerts, frontmatter, footnotes, compact tables |
| `.yamlfix.toml` | Block-style sequences, line length 9999, single blank lines |
| `mise.toml` / `mise.lock` | mdformat 1.0.0 with the plugins `mdformat-footnote`, `mdformat-frontmatter`, `mdformat-gfm`, and `mdformat-gfm-alerts` (the `with` option, the same list as the hook `additional_dependencies` in `.pre-commit-config.yaml`), yamlfix 1.19.1, yamllint 1.38.0, uv; `idiomatic_version_file_enable_tools = ["python"]` so mise reads `.python-version`; `UV_PYTHON_PREFERENCE = "only-system"` so uv uses mise's Python and downloads none; the `unit` task runs the unit tests (flaky-tests and CI watch scripts) with `uv run --no-project`, and the `test` task runs `tests/agents.sh` and `mise run unit` |
| `.python-version` | `3.12`, the Python for the tests and the floor in the scripts' PEP 723 `requires-python` |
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
| uv (mise) and Python 3.12 (`.python-version`) | Run the unit tests, and `uv run --no-config --script` runs the `flaky-tests` script (standard library only) |
| Codecov test analytics API | Source of test results for `flaky-tests` (`CODECOV_API_TOKEN` in the shell environment) |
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
| Testing | `tests/agents.sh` (plain bash) and `mise run unit` (the flaky-tests and CI watch script tests on the Python in `.python-version`), both run in pre-commit; no coverage checks; no sentence checks and no long per-agent case tables (see Gotchas) |

## Gotchas

- `install.sh` copies files and must not create symlinks. KiroCrew refuses a symlinked agent spec (`kirocrew doctor`: "default custom agent has no installed spec"), and `kiro-cli chat --v3` skips symlinked steering files (kirodotdev/Kiro#9787). Re-run `./install.sh` after every change here, and edit this repo, never the copies in `~/.kiro`.
- `agents/*.json` are generated. Edit `agents/src/<agent>.json` or a fragment in `agents/src/fragments/`, run `agents/build.sh`, and commit the sources and `agents/*.json` together. A hand edit to `agents/*.json` makes `agents/build.sh --check` fail. Don't put anything named `*.json` directly in `agents/` without a source: `install.sh` copies `agents/*.json` (not subdirectories), and the build rejects a spec with no source.
- A prompt over 2,000 characters lives in `agents/prompts/<agent>.md`, loaded through the agent's `resources` (`file://~/.kiro/prompts/<agent>.md`), and the `prompt` field keeps only the role, the safety limits, a `Follow <agent>.md for the steps.` line, and the verdict line rule. Re-run `./install.sh` to install the prompt files, because the installed agent reads `~/.kiro/prompts`, not this repo.
- The `mise-lock` hook comes from the private `bamboohealth/blue-precommit-hooks` repo, so `pre-commit` fails for anyone without access.
- The `exclude: ^(\.md)$` on the whitespace hooks matches only a file named `.md`, so those hooks still run on markdown files.
- Skills live in `skills/<name>/SKILL.md` (now `skills/cab`, `skills/flaky-tests`, `skills/blue-support-triage`, and `skills/blue-priority`) and are installed by the `README.md` skills command, not by `install.sh`. Every `SKILL.md` must pass the Public Repository Rules before it is committed.
- `skills/blue-support-triage/config/blue-triage.json` is anonymized under the Public Repository Rules. Keep every ID and UUID exactly as Jira and Confluence hold it, store people only as `<Role> <Letter>` aliases with their account IDs, and never store the mapping from an alias to a person anywhere (file, comment, commit message, test, or PR text). Customer names are allowed in the Jira text the triage agents write, never in this repo. A config change reaches the agents only after merge plus `npx skills update`.
- `/mcp add`, `/mcp remove`, and Kiro upgrades write to the active agent file, which is a copy of the file in `agents/`. Copy useful changes back into `agents/src/` and run `agents/build.sh` before the next `./install.sh` overwrites them, then review `git diff` for literal hostnames and tokens.
- Kiro expands `${VAR}` only in MCP `env` and `headers` values, not in `url` or `args`. That's why ScaleOps runs through an `sh -c` wrapper around `mcp-remote`.
- Every MCP package in `agents/src/fragments/mcp/` is pinned to an exact version (`pkg@x.y.z` for npx, `pkg==x.y.z` for uvx), with no automatic bump, and `tests/agents.sh` fails on a floating one. How to bump one: [docs/agent-design.md](docs/agent-design.md#pinned-mcp-package-versions).
- The `atlassian`, `github`, and `aws-knowledge` MCP entries (and `grafana` and `sumo-mcp-readonly`) must stay byte-identical in every agent that lists them (`blue-kc-test` has none). Each lives once in `agents/src/fragments/mcp/`, pulled in with `{"$include": "mcp/<server>"}`. Reasons: [docs/agent-design.md](docs/agent-design.md#identical-atlassian-github-and-aws-knowledge-entries).
- The `flaky-tests` script reads `CODECOV_API_TOKEN` from the shell environment (the vault resolves `secret://` only in MCP `env`), uses the standard library only, and keeps its PEP 723 block (`requires-python = ">=3.12"`, `dependencies = []`). The agent runs it with `uv run --no-config --script`, and `spawn_run` needs uv on its PATH (`mise use -g uv@latest`). Details: [docs/agent-design.md](docs/agent-design.md#blue-kc-flaky-triage).
- `crons/ci_watch.py` is installed by `install.sh` into `~/.kiro/crew/crons`: edit the repo copy, never the installed one. It uses only the standard library plus `kiro_crew.cron_script`, runs on KiroCrew's bundled Python 3.12 (never `uv run`), and every exit path must raise `Done` with a message that ends with the act line. Design: [docs/agent-design.md](docs/agent-design.md#ci-watch-cron).
- `blue-kc-renovate-triage` uses the `renovate-pr-triage` skill, installed separately from a private skills repo and not in this repo. Don't copy its content here, and use placeholders (`<owner>`, `<app>`, `<repo>`, `<package>`) instead of real org, app, repo, or package names. The agent has no shell.
- `blue-kc-support-triage`, `blue-kc-support-investigator`, and `blue-kc-triage-verifier` are read-only: they draft numbered actions, and `blue-kc-orchestrator` does every Jira write after the user approves it by number. Each reads the triage config from the installed skill folder (`~/.agents/skills/blue-support-triage/config/blue-triage.json`), never from this repo, so a change reaches them only after merge plus `npx skills update`. Keep their kubectl contexts as `<ctx>` in the agent files and tests. Never widen their reads to a clone, `~/**/repos/**`, or `~/**`, and keep the investigator's `blue-priority` read to the one file `references/release-table.md`. Details: [docs/agent-design.md](docs/agent-design.md#support-triage-agents).
- `blue-kc-priority` reads only `~/.agents/skills/blue-priority/**` and `~/.agents/skills/blue-support-triage/config/**`, never that skill's `SKILL.md` or `references/`. Its one GitHub tool, `get_file_contents`, can read any repo the token reaches (V3 can't limit arguments), so its prompt limits it to the config's release management repo, ref, and deploy list folder. The agent writes nothing: `blue-kc-orchestrator` stores its report in the priority queue artifact (the only store and the lock) and sets Jira priorities in step 7b. This repo creates no cron for it: the user adds it by hand after the README smoke tests. Details: [docs/agent-design.md](docs/agent-design.md#blue-kc-priority).
- `blue-kc-release-review` follows the private `pre-release-review` and `post-release-review` workspace skills, which are not in this repo. Never copy their content, cluster contexts, AWS profiles, account or registry IDs, dashboard IDs, repo names, or people's names into the agent, docs, or tests: use placeholders (`<workspace repo>`, `<ctx>`, `<profile>`) and synthetic test values (`ctx-a`, `prof-a`, `r1`, `BLUE-1`, `o/r`). Its V2 shell regexes are the real gate. Never widen its writes beyond `drafts/**`, `manifest.txt`, and `deployed.tsv` under `/tmp/BLUE-*/` (a written `.git/config` makes an allowed `git -C` command run a program, and macOS paths are case-insensitive). Never widen its reads back to `~/**`: reads are an allow list, and its workspace globs must not name the workspace folder or a private repo. Details: [docs/agent-design.md](docs/agent-design.md#blue-kc-release-review).
- Kiro doesn't reload a change that only touches an agent's `resources` files in a running session. Restart the session after editing `agents/prompts/blue-kc-pipeline.md`.
- The pipeline lives only in `agents/prompts/blue-kc-pipeline.md`, which only `blue-kc-orchestrator` lists in `resources`. Don't move it into `steering/`: every agent loads `~/.kiro/steering/**/*.md`, so the stage agents would pick it up too.
- Every agent file carries both V2 `toolsSettings` (read by Kiro CLI V2 and KiroCrew's gate) and V3 `permissions.rules`. Change both together. Write one command per `allowedCommands` entry: KiroCrew enforces shell limits only through `denyByDefault: true` plus `allowedCommands`. Run `kiro-cli agent upgrade <copy of agents/> --dry-run` only against a copy, never against `agents/` or `~/.kiro/agents`. The exceptions (V3-only deny rules) and the reasoning are in [docs/agent-design.md](docs/agent-design.md#kiro-cli-v2-and-v3-settings).
- `blue` and `blue-planner` are plain Kiro CLI agents, not KiroCrew agents: no `crew` block, no `spawn_run`, no verdict lines. Only `blue-kc*` run under KiroCrew, and only `blue-kc-orchestrator` delegates. `blue-planner` duplicates its tool, shell, and V3 lists instead of sharing them with `blue-kc-planner`, so edit each file on its own, and keep it read-only: no `fs_write` allow, an `fs_write` deny, no build, test, `rg`, `git blame`, or scanner shell commands, a shell deny on `*` that excludes only its allow list, no `code` tool, and the shell denies for redirection, substitution, `&`, newlines, `(`, and `--output` tricks in `git diff`, `git log`, and `git show` (`git log` and `git show` also deny `%` and `--show-signature`). `blue` has full access by the user's decision and no deny rules, so don't add any. Both carry the same `agentSpawn` hook. `tests/agents.sh` checks all of this. Reasons: [docs/agent-design.md](docs/agent-design.md#blue-and-blue-planner).
- The `blue-kc-dev` V3 denies block the direct `git push`, `gh pr create`, and `gh pr merge` commands and the listed GitHub write tools. They are not a complete lock: the known gaps are in [docs/agent-design.md](docs/agent-design.md#v3-only-deny-rules).
- `blue-kc-publisher` opens a PR with `gh pr create --base <main or a BLUE- branch> --head <branch> [--draft] --fill-first --body-file /tmp/pr-<repo>-<branch>.md` (a stacked PR uses a `BLUE-` base, and an epic story PR an `epic/BLUE-<n>-<description>` base, which `--head` may also be for the epic PR to `main`; V2 requires `--head` and `--base` once each in either order, with the other flags around them, V3 only this order) and edits the description with `gh pr edit <n> --body-file ...`. `blue-kc-orchestrator` writes the body file, and without its path the publisher reports `BLOCKED`. It uses `update_pull_request` for title edits only. Rules: [docs/agent-design.md](docs/agent-design.md#blue-kc-publisher).
- V3 shell, web, and MCP patterns treat `*` as the only wildcard (see the [Kiro permissions docs](https://kiro.dev/docs/permissions)), so `?` and `[` are literal in V3 rules and the V2 regexes are the real gate. Details and the post-install smoke test: [docs/agent-design.md](docs/agent-design.md#v3-wildcards).
- `blue-kc-reviewer` may run the CodeRabbit CLI (`coderabbit review --agent`, `coderabbit auth status`), which uploads the diff to CodeRabbit. Its V2 regex allows only fixed review flags (not `--config`, `-c`, or `--api-key`), and a V3 deny backs it up. Login and logout aren't allowed. Details: [docs/agent-design.md](docs/agent-design.md#blue-kc-reviewer-and-the-coderabbit-cli).
- KiroCrew keeps its own generated copies of agent specs in `~/.kiro/crew/mcp-gateway/agents/` and appears to regenerate them at startup (unconfirmed). Restart KiroCrew after changing agents.
- `blue-kc-sre-investigator` is read-only (no shell, no write tool, reads only `~/.agents/skills/sumo/**`), and `blue-kc-orchestrator` does every Slack post and Jira write in its "SRE Alerts" section. The local config `~/.kiro/blue-sre-alerts.json` holds the real channel, bot, app, and owner IDs and the Grafana host: never commit it, and keep every ID, host, and channel name out of files, tests, commit messages, and PR text (use `<channel id>`, `<user id>`, `<grafana host>`, `<rule uid>`, `<instance>`, and synthetic fixtures). A known-bug Jira comment is deduped by its `blue-sre-alert:` marker line (author and `updateAuthor` checked, 24 hours from `created`), and it fails closed: a failed or incomplete comment read, or a failed ledger read, posts nothing. Step 4 adds the one ledger row of each investigation, and later steps update it. A `failed` investigation counts toward the hourly cap but not the 6 hour repeat check, and its thread reply tags the owner, so the next fire of the same alert is investigated again. Creating a ticket needs the owner's `create` reply in the thread of a `new` or `regression-of=<KEY>` row, and a related key that `create` links must also appear in the findings post the owner saw. A ticket key in a report is untrusted: it must match `^BLUE-[0-9]+$` and be in project `BLUE` before any comment or link. The investigator has no AWS server because `aws-pmp-prod` runs with `--read-only`: never remove that flag from its fragment. Details: [docs/agent-design.md](docs/agent-design.md#blue-kc-sre-investigator).
- The credit log `~/.local/state/blue-credits/ticket-credits.jsonl` is a local file outside this repo and outside `~/.kiro/crew`. The user creates it (steps in the README section "credits per ticket in Grafana"), and `blue-kc-orchestrator` never does. Never commit a copy: it holds real ticket keys and run ids. Details: [docs/agent-design.md](docs/agent-design.md#kiro-credits-per-ticket).
- `tests/agents.sh` checks permissions, the generated specs, MCP entries and secrets, public-data shapes, the config schema, and a short `# (safety rules)` block. The per-agent shell and read case lists keep one accept case per allowed form and one reject case per way a rule could be widened (a flag, a metacharacter, a path escape, another subcommand, a chain). Don't restate each regex as a long case table: the V2 regex and the runtime smoke tests in `README.md` are the real gate, and each extra case costs an edit whenever a rule changes. Don't add sentence checks (anchors that grep a prompt, doc, README, or steering file for wording, with must-fail fixtures): they prove the words exist, not that an agent follows them, and each wording change then costs edits to the prompt, the docs, the anchor, and its fixtures. Add a phrase to the safety rule block only for a rule whose loss would leak data, write without approval, or widen what an agent can reach, as one plain check with no fixture. The Mutation Check in `steering/tests.md` applies to new or changed checks in `tests/`. With the sentence checks removed, a prompt or doc wording change changes no test, so it hardly ever applies.
- The mise skip rule (scanners, `npm audit`, `bundle-audit`, `mise use -g`, `mvn`, and `gh` run through mise shims that load the working folder's mise config) is written out in `agents/prompts/blue-kc-security.md`, `agents/prompts/blue-kc-planner.md`, and `agents/prompts/blue-planner.md`, and its path list is repeated in the `blue-kc-security` row of `README.md` and in [docs/agent-design.md](docs/agent-design.md#blue-kc-security-scanners). Change all five together and check with `grep -F` that a shared sentence is identical in each. Only a nested worktree of the same repository triggers the parent-folder skip: a parent folder that is a different repository doesn't.
