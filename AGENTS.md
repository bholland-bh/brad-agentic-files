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
      shell-git-read.json # read-only git allowedCommands (reviewer, security, test)
      secret-paths.json   # secret-holding V2 read deniedPaths (flaky triage, renovate triage, release review, support triage, investigator, verifier)
  blue.json               # plain Kiro CLI agent (not KiroCrew): full access by the user's decision, no deny rules, works with the user directly, no crew block, never delegates
  blue-planner.json       # plain Kiro CLI planner (not KiroCrew): read-only for files, shell, GitHub, and Atlassian in V2 and V3, talks to the user, hands an approved plan to blue; shares no lists with blue-kc-planner
  blue-kc-orchestrator.json            # main KiroCrew agent and only delegator: ops and research, runs the pipeline with spawn_run
  blue-kc-planner.json    # KiroCrew planner: no write tool, read-only shell, never spawns; returns questions or a plan to blue-kc-orchestrator
  blue-kc-dev.json        # implementer: implements, finds and runs the repo's linters and pre-checks, commits, never publishes; atlassian, aws-knowledge, github, opentofu MCP only
  blue-kc-reviewer.json   # read-only diff review against the original task and plan
  blue-kc-security.json   # read-only security review with scanners, gated on app and infra diffs
  blue-kc-test.json       # runs tests, coverage, and test asset compile, gated on repo tests; no linters (blue-kc-dev finds and runs those)
  blue-kc-publisher.json  # publishes branches and opens PRs (`gh pr create` and `gh pr edit` with a /tmp/pr-*.md body file from blue-kc-orchestrator, create_pull_request as fallback, update_pull_request for title edits); rebases an unpublished branch only without file overlap, update_pull_request_branch for a published one only after its push, when asked, with the reason; no write tool, limited shell, atlassian and github MCP only
  blue-kc-ci-reviewer.json  # reads GitHub, Jenkins, and Codecov results for the PR
  blue-kc-flaky-triage.json # weekly read-only flaky test triage; its only shell command is the flaky-tests script; drafts one ticket per application
  blue-kc-renovate-triage.json # read-only stale Renovate PR triage; no shell and no write tool; reads only its skill folder; drafts one ticket per root cause
  blue-kc-release-review.json # read-only pre- and post-release review research; fixed read-only git, kubectl get, aws, and gh api shell forms; reads only an allow list (steering, prompts, skills, the workspace skills, clones, and AGENTS.md, /tmp/BLUE-*/); writes only drafts/, manifest.txt, and deployed.tsv under /tmp/BLUE-*/, never wt/, infra/, or .git; never posts or creates tickets
  blue-kc-support-triage.json # read-only BLUE Support triage: candidates, requirements checks, link search, comment drafts; no shell and no write tool; reads only the blue-support-triage skill folder; atlassian read tools only
  blue-kc-support-investigator.json # read-only investigation of one triage ticket per run; shell only kubectl --context <ctx> -n <ns> get for seven kinds; reads only the blue-support-triage and sumo skill folders and blue-priority/references/release-table.md; named atlassian, github, grafana, and sumo read tools
  blue-kc-triage-verifier.json # read-only check of every triage and investigation draft before any Jira write; no shell and no write tool; reads only the blue-support-triage and blue-priority skill folders; atlassian read tools and four github read tools; a priority mode checks the priority agent's changed rows and release table
  blue-kc-priority.json   # read-only BLUE priority queue: classify (eight buckets) or release-table; no shell and no write tool; reads only the blue-priority skill folder and blue-support-triage/config/; six atlassian read tools (no getConfluenceContent) and github get_file_contents only; blue-kc-orchestrator writes its report to the priority queue artifact
  prompts/                # prompt files, copied into ~/.kiro/prompts
    blue-kc-pipeline.md   # blue-kc-orchestrator delegation pipeline, verdicts, and fix-loop rules
    blue-kc-orchestrator.md            # blue-kc-orchestrator entrypoint rules and handoff table
    blue-kc-dev.md        # blue-kc-dev workflow, origin/main base, IMPLEMENTED/BLOCKED verdict
    blue-kc-publisher.md  # blue-kc-publisher publish and PR rules, PUBLISHED/BLOCKED verdict
    blue-kc-planner.md    # blue-kc-planner rules and QUESTIONS/PLAN_READY verdict
    blue-kc-test.md       # blue-kc-test steps, TESTS_PASS/TESTS_FAIL verdict
    blue-kc-reviewer.md   # blue-kc-reviewer steps, test quality and mutation check review, APPROVED/NEEDS_CHANGES verdict
    blue-kc-ci-reviewer.md # blue-kc-ci-reviewer steps, CodeRabbit thread rules, CI_PASS/CI_FAIL/CI_PENDING verdict
    blue-kc-flaky-triage.md # blue-kc-flaky-triage steps and report format
    blue-kc-renovate-triage.md # blue-kc-renovate-triage steps and report format
    blue-kc-release-review.md # blue-kc-release-review inputs, gates, command forms, and RELEASE_REVIEW_* verdict
    blue-kc-support-triage.md # blue-kc-support-triage inputs, steps, report, SUPPORT_TRIAGE_* and NO_UNTRIAGED_TICKETS verdicts
    blue-kc-support-investigator.md # blue-kc-support-investigator inputs, cluster forms, new value, drafts, INVESTIGATION_* verdict
    blue-kc-triage-verifier.md # blue-kc-triage-verifier checks, item table, TRIAGE_VERIFIED/TRIAGE_REJECTED/VERIFY_FAILED verdict, and the priority mode with PRIORITY_VERIFIED/PRIORITY_REJECTED
    blue-kc-priority.md   # blue-kc-priority inputs, classify and release-table steps, report, PRIORITY_REPORT_READY/PRIORITY_REPORT_FAILED verdict
docs/
  agent-flow.md           # flow charts of the blue-kc-orchestrator pipeline
  agent-design.md         # why the specs are built this way: V2 and V3 rules, shared MCP entries, publisher rules
steering/                 # Kiro steering files, copied into ~/.kiro/steering
  blue-jira.md            # BLUE Jira ticket workflow and field rules
  coderabbit.md           # CodeRabbit review threads: who finds, fixes, dismisses, and replies
  git.md                  # branch base and staying up to date with main
  public-repo.md          # check commits and PR text against a repo's Public Repository Rules
  tests.md                # test and coverage rules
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
  agents.sh               # agent spec checks: build --check, valid JSON, identical shared MCP entries, secret:// env values, every literal V2 `toolsSettings.shell.allowedCommands` entry (no regex metacharacters) is also a V3 shell allow match, every V2 `allowedCommands` entry is at most 1024 characters (the KiroCrew limit), `blue` and `blue-planner` have no `crew` key, the same `agentSpawn` hook, and no literal URL beyond the shared MCP entries, `blue` has no `effect: deny` rule, exactly one `all` allow rule, no shell `denyByDefault`, and `"*"` tools in V2, `blue` has no V2 deny (no non-empty `denied*` list such as `deniedPaths` or `deniedCommands` and no `denyByDefault: true` under `toolsSettings`, and no top-level `disabledTools` or `deniedTools`), `blue-planner` is read-only (no `fs_write` allow and a V3 `fs_write` deny, empty V2 `write.allowedPaths`, no write, build, `rg`, or `gh auth status` with arguments in the shell lists, a V3 shell deny on `*` whose `exclude` equals the allow list, V3 and V2 shell rules that reject output redirection, command substitution, a lone `&`, newlines, and `(` (zsh process substitution and glob qualifiers), V3 and V2 rules that reject `--output` in `git diff`, `git log`, and `git show` even when quotes, a backslash, `$`, or braces hide it, deny cases for each write, build, scanner, and `gh` write command (V2 and V3) so a regression fails even if the forbidden-command regex misses its entry, no bare `@atlassian` or `@github` and no `code` tool in `tools`, no `github/*`, `atlassian/*`, or `*` in the V3 `mcp` allow rule, and `github/*` and `atlassian/*` denies that exclude exactly the named tools), the publisher's `gh pr create` and `gh pr edit` rules accept only the exact forms (V2 and V3, including the `exclude` lists), the test agent's shell rules allow webpacker, shakapacker, rails, and the Python commands (`python` and `python3` with `-m unittest` or `-m pytest`, `uv run`, `uv sync`, `pyenv exec`, `poetry` with `install`, `run pytest`, or `run coverage`), the repo's test tools called directly (mise shims pick their versions), `mise exec --` only before `./mvnw` and `./gradlew` (wrapper scripts, not shims), before `mvn` (as `mise exec -- mvn ...` or `mise exec java@<N> maven@<M> -- mvn ...`, where the V2 regex and the V3 denies together limit the selectors), and before `bats` with `tests/` arguments, and a few read-only mise commands (`mise install`, `mise run`, `mise ls`, `mise trust` with no arguments, `mise which`, `mise --version`), and deny near misses, any other `mise exec` command (for example `mise exec -- bundle exec rspec`), V3 commands that contain `mise use`, `unuse`, `set`, `settings`, `config set`, `up`, `plugins`, or `self-update`, chained `mise` commands, the linters and static checks that `blue-kc-dev` owns (rubocop, brakeman, and sam validate), and absolute interpreter paths such as `/usr/bin/python3` with the same V2 and V3 evaluation, and the V2 regex alone limits `pip install -r` to one file name, `RAILS_ENV=test` is allowed only before `bundle exec rake`, `rails`, `rspec` and `parallel_rspec` (other `RAILS_ENV` values and other env prefixes are denied, except `CI=true` directly before `mise exec -- bats` with `tests/` arguments), and a check confirms the four commands and their ` *` forms appear in V2, the V3 allow rule and the V3 `exclude` list, no other `NAME=` entry exists apart from the `CI=true` ones, and V2 has exactly four `RAILS_ENV=test ` entries, another check confirms `CI=true` has exactly one V2 regex, one V3 allow match, and one V3 `exclude` entry (all for `CI=true mise exec -- bats` with `tests/` arguments) and appears in V3 denies only as `CI=true mise exec -- bats*` matches, `bats` is allowed only with `tests/<name>.bats` paths or `tests/`, also as `mise exec -- bats ...` and `CI=true mise exec -- bats ...` (no option, no other env prefix, absolute path, `..`, or metacharacter, with V3 denying the metacharacters, `..`, and a `/`, `~`, or `-` argument, and the V2 regex alone limiting each argument), the flaky triage agent's shell rules accept only `uv run --no-config --script` plus the flaky-tests script and deny metacharacters, `=`, process substitution, newlines, the forms without `--no-config`, and the `--python`, `--directory`, and `--env-file` options, `uv --directory`, a `UV_PYTHON=` prefix, and `uv tool run`, and its V3 `fs_read` hard deny and V2 `read.deniedPaths` leave only the skill folder readable, the Renovate triage agent has no shell and no write tool and the same skill-folder read checks, the eight read-only agents with named MCP tools (blue-planner, the flaky and Renovate triage agents, the release review agent, the three support triage agents, and the priority agent) pass one shared check, no agent source has a `prompt` over the length limit and every `file://~/.kiro/prompts/<name>.md` resource has its `agents/prompts/<name>.md` file, the release review agent's shell rules accept only its read-only git, kubectl, aws, and gh forms (V2 and V3, with hostile kubectl forms that both must refuse: a verb before a decoy trailing `get`, options before `get`, `#`, tab and other whitespace tricks, `-o=`, file-reading output formats, connection options, a repeated `-A`, quotes that split a denied word, and `Secret` case variants, plus a V2-only check for unknown options, extra words, a second `git diff` word before `--`, and `https://` values outside `--queue-url`, and a V2 check that no git word can hold a `..` path part) and deny `%G` format placeholders and a `lambda get-function-configuration`, `lambda list-functions`, or `cloudformation describe-stacks` without a `--query` from its field list, its reads in V3 and in V2 `read`, `grep`, and `glob` allow exactly the read allow list (with a V3 catch-all deny that excludes exactly it) and deny on top the shared secret-path list, credentials file and dot folder shapes (not every name that holds `credential`), SQL dump, key, history, git config, `.envrc`, and Terraform state files, and `..` paths (V2 exactly that list), its writes stay in `/tmp/BLUE-*/drafts/**`, `manifest.txt`, and `deployed.tsv` and never reach `wt/`, `infra/`, a `.git` path, or a `..` path (including case-variant, `./`, and `drafts/../` spellings), and it names each GitHub, Atlassian, and Grafana tool, and its `prompt` field has the Follow line, the verdict line rule, and the prompt file's verdict names, every `blue-kc-*` agent is in the orchestrator's crew lists, the CI watch is wired (the pipeline prompt names `ci_watch.py:run`, `cron_add`, `cron_list`, and `cron_remove`, no prompt or doc names `monitor_watch`, `monitor_inspect`, `monitor_update`, or `monitor_stop`, `install.sh` names `crew/crons`, and `crons/ci_watch.py` exists; `PROMPT_DIR`, `DOCS_DIR`, `CRON_DIR`, and `INSTALL_SCRIPT` override the paths), no agent source, `mise.toml`, or `.pre-commit-config.yaml` names `/usr/bin/python3` while `.python-version` exists (`MISE_TOML`, `PRECOMMIT_CONFIG`, `PYTHON_VERSION_FILE`, and `AGENT_SRC_DIR` override the paths), and the test quality rules are wired into `steering/tests.md`, the dev prompt, the reviewer prompt, and the pipeline, and the `Uncoverable lines` and `code text` anchors stay in the steering and in the dev, test, pipeline, reviewer, publisher, and CI reviewer prompts, and the `approved by the user` anchor stays in the steering and in the pipeline, test, CI reviewer, and publisher prompts, and the planner question anchors stay in the planner, pipeline, and orchestrator prompts (anchors only, `STEERING_DIR` and `PROMPT_DIR` overrides), and the Jira batch comment anchors stay (`one comment per ticket per batch` and `even when the assignment is skipped` in the steering, the blocked-publisher rule `Post nothing while a publisher in the batch is` `BLOCKED` in the pipeline, `jira_comment: skip` in the publisher, pipeline, and orchestrator prompts; a fixture without an anchor must fail and its output must name the changed file), and the support triage checks: the two triage skills and their config hold no public-data shape (an email outside `@example.invalid`, an AWS profile other than the config's `regression_env.context`, a 12-digit number once the config's ID values and UUIDs are removed, a hostname other than `hbuco.atlassian.net`, a US state, district, or territory name, or in the config two adjacent capitalized words outside the aliases, group names, product names, and the release review name), the config follows schema v2 (`jq`: keys and types, alias, role, and account ID shapes, each alias prefix paired with its role, numeric page and folder IDs, the release management repo and `main` ref, no `..` deploy list folder, known class IDs and ranks, no `name`, `display_name`, `email`, `title`, `customer`, or `state` key, `product_repos` keys equal to the five option IDs in `steering/blue-jira.md`, a `nonprod` context, and a non-empty `priority.exclude_summary_prefixes` with no email, 12-digit number, or name-shaped pair beyond the release review name), its release patterns accept and reject sample names, no skill or steering file names a private triage config path, and the `Patient A`, 3-log-line, and marker anchors stay in the skills and `steering/blue-jira.md`; each runs on built-in fixtures too (`TRIAGE_CONFIG`, `TRIAGE_SKILL_DIRS`, and `STEERING_DIR` overrides), and the support triage agent checks: the triage agent and the verifier have no shell, none of the three has a write tool or an Atlassian write tool, each reads only its skill folders (the investigator also `blue-priority/references/release-table.md`, with every other `blue-priority` path denied), each names its MCP tools (`check_named_mcp` now also covers Grafana and Sumo) and exactly its GitHub tools and seven Atlassian read tools (no `discover` or `executeRead`), the investigator runs only `kubectl --context <ctx> -n <ns> get` for seven kinds (V2 and V3, with V3 backstop denies for other verbs, comments, whitespace tricks, output formats before or after `get`, extra words and options, and `prod` contexts and namespaces, plus a V2-only check), each prompt field has the Follow line and the same verdict names as its prompt file, the six agent files hold no public-data shape or URL, and the `Patient A`, 3 log line, and orchestrator wiring anchors stay, and the priority agent checks: no shell and no write tool, reads only `blue-priority/**` and `blue-support-triage/config/**` (`check_skill_reads` takes a subfolder extra that ends in `/**`, and denies that skill's `SKILL.md`, `references/`, and other folders), exactly `get_file_contents` for GitHub and six Atlassian read tools (the seven without `getConfluenceContent`), the KiroCrew denies, the verdict names of the agent and of both verifier modes, its two files in the shape and URL check, and the `Patient A` anchor plus the orchestrator's priority queue anchors (the exact title, `retries`, retry limit, `nothing is marked removed`, `ref`, verdict line, `updated` offset rule, and `short row count mismatch` text, and the verifier's `runs the scope JQL once`, `isLast: true`, `never cap them`, and `short rows:` count line, and the priority prompt's `never left out`) and the README's `cron by hand` (`README_FILE` override), the Jira priority checks (the config's `priority.jira_*` schema with nine failing mutants, the `## Jira Priority`, `blue-priority:`, and `Run on request` anchors with fixtures, nine step 7b phrases (the comment retry whatever its `priority` cell holds, the failed confirm read cell, the dry run `held` name check, the dry run's unchanged `set`, `human`, and `failed` cells, a failed read never read as no marker, the owner lookup failure warning and footer, the late comment, and the failed count cap) that each have a fixture that breaks them, a late-marker check that builds a regex from the `bucket=<1|2|3|none>` alternatives in `steering/blue-jira.md` and applies it to marker lines that must match and lines that must not, with three steering fixtures that must fail, and a check that the priority agent's prompt never names `editJiraIssue`), and the priority queue scope check (the `## Scope` block of the priority skill is exactly the Support-only JQL, no prompt, doc, or README holds the old Bug scope, with four failing fixtures), and the `marker author check` anchor in both triage skills, `steering/blue-jira.md`, and the support triage, priority, and verifier prompts (and `updateAuthor` in all but the steering)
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
| `mise.toml` / `mise.lock` | mdformat 1.0.0, yamlfix 1.19.1, yamllint 1.38.0, uv; `idiomatic_version_file_enable_tools = ["python"]` so mise reads `.python-version`; `UV_PYTHON_PREFERENCE = "only-system"` so uv uses mise's Python and downloads none; the `unit` task runs the unit tests (flaky-tests and CI watch scripts) with `uv run --no-project`, and the `test` task runs `tests/agents.sh` and `mise run unit` |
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
| Testing | `tests/agents.sh` (plain bash) and `mise run unit` (the flaky-tests and CI watch script tests on the Python in `.python-version`), both run in pre-commit; no coverage checks |

## Gotchas

- `install.sh` copies files and must not create symlinks. KiroCrew refuses a symlinked agent spec (`kirocrew doctor`: "default custom agent has no installed spec"), and `kiro-cli chat --v3` skips symlinked steering files (kirodotdev/Kiro#9787). Re-run `./install.sh` after every change here, and edit this repo, never the copies in `~/.kiro`.
- `agents/*.json` are generated. Edit `agents/src/<agent>.json` or a fragment in `agents/src/fragments/`, run `agents/build.sh`, and commit the sources and `agents/*.json` together. A hand edit to `agents/*.json` makes `agents/build.sh --check` fail. Don't put anything named `*.json` directly in `agents/` without a source: `install.sh` copies `agents/*.json` (not subdirectories), and the build rejects a spec with no source.
- A prompt over 2,000 characters lives in `agents/prompts/<agent>.md`, loaded through the agent's `resources` (`file://~/.kiro/prompts/<agent>.md`), and the `prompt` field keeps only the role, the safety limits, a `Follow <agent>.md for the steps.` line, and the verdict line rule. Re-run `./install.sh` to install the prompt files, because the installed agent reads `~/.kiro/prompts`, not this repo.
- The `mise-lock` hook comes from the private `bamboohealth/blue-precommit-hooks` repo, so `pre-commit` fails for anyone without access.
- The `exclude: ^(\.md)$` on the whitespace hooks matches only a file named `.md`, so those hooks still run on markdown files.
- Skills live in `skills/<name>/SKILL.md` (now `skills/cab`, `skills/flaky-tests`, `skills/blue-support-triage`, and `skills/blue-priority`) and are installed by the `README.md` skills command, not by `install.sh`. Every `SKILL.md` must pass the Public Repository Rules before it is committed.
- `skills/blue-support-triage/config/blue-triage.json` is anonymized under the Public Repository Rules. Keep every ID and UUID exactly as Jira and Confluence hold it, store people only as `<Role> <Letter>` aliases with their account IDs, and never store the mapping from an alias to a person anywhere (file, comment, commit message, test, or PR text). Customer names are allowed in the Jira text the triage agents write, never in this repo. A config change reaches the agents only after merge plus `npx skills update`. `tests/agents.sh` checks its shape and schema.
- `/mcp add`, `/mcp remove`, and Kiro upgrades write to the active agent file, which is a copy of the file in `agents/`. Copy useful changes back into `agents/src/` (the agent's source, or the shared fragment for a shared MCP entry) and run `agents/build.sh` before the next `./install.sh` overwrites them, then review `git diff` for literal hostnames and tokens before committing.
- Kiro expands `${VAR}` only in MCP `env` and `headers` values, not in `url` or `args`. That's why ScaleOps runs through an `sh -c` wrapper around `mcp-remote`.
- The `atlassian`, `github`, and `aws-knowledge` MCP entries must stay byte-identical in every agent that lists them, including `blue` and `blue-planner` (`blue-kc-test` has no MCP servers). Each lives once in `agents/src/fragments/mcp/`, pulled in with `{"$include": "mcp/<server>"}`, and `tests/agents.sh` checks that it has one value. The reasons, the `github` header, and the read-only agents' tool lists are in [docs/agent-design.md](docs/agent-design.md#identical-atlassian-github-and-aws-knowledge-entries).
- The `flaky-tests` script reads `CODECOV_API_TOKEN` from the shell environment, not from `secret://` (the vault resolves only in MCP `env`). It must keep the standard library only and the PEP 723 block (`requires-python = ">=3.12"`, `dependencies = []`). The agent runs it with `uv run --no-config --script` (`--no-config` keeps a stray `.python-version` or `uv.toml` from steering uv, and `python -I` is gone, so `PYTHON*` and `UV_*` variables from the parent shell apply). `spawn_run` needs uv on its PATH: run `mise use -g uv@latest` once, then the README smoke step. Skill changes reach `~/.agents/skills` only after merge plus `npx skills update`.
- `crons/ci_watch.py` is installed by `install.sh` into `~/.kiro/crew/crons`: edit the repo copy, never the copy there (the next `./install.sh` backs up and overwrites it). It must use only the standard library plus `kiro_crew.cron_script`. KiroCrew runs the script with its bundled Python 3.12, and the PEP 723 block at the top of the file (comments only) records that floor. Don't run it with `uv run`: `kiro_crew` comes from the host. `tests/test_ci_watch.py` runs on the Python in `.python-version` with a stub of that module. Its job arguments are JSON in the cron message, and every exit path must raise `Done` with a message that ends with the act line. The design is in [docs/agent-design.md](docs/agent-design.md#ci-watch-cron).
- `blue-kc-renovate-triage` uses the `renovate-pr-triage` skill, which is installed separately from a private skills repo and is not in this repo. Don't copy its content here, and don't put real org, app, repo, or package names in the agent, docs, or tests: use placeholders such as `<owner>`, `<app>`, `<repo>`, and `<package>`. The agent has no shell, so it needs no allowlist entry for `gh` or `npx`.
- `blue-kc-support-triage`, `blue-kc-support-investigator`, and `blue-kc-triage-verifier` are read-only: they draft numbered actions, the verifier checks every draft, and `blue-kc-orchestrator` does every Jira write after the user approves it by number. Each reads the triage config from the installed skill folder (`~/.agents/skills/blue-support-triage/config/blue-triage.json`), never from this repo or the task, so a config or skill change reaches them only after merge plus `npx skills update`. Keep their kubectl contexts as `<ctx>` in the agent files and tests: V2 can't pin the context, so the investigator's prompt limits it to the config's `regression_env.context`. Never widen their reads to a clone, `~/**/repos/**`, or `~/**`, and keep the investigator's `blue-priority` read to the one file `references/release-table.md`. Details: [docs/agent-design.md](docs/agent-design.md#support-triage-agents).
- `blue-kc-priority` reads only `~/.agents/skills/blue-priority/**` and the config folder of the triage skill (`~/.agents/skills/blue-support-triage/config/**`), never that skill's `SKILL.md` or `references/`, so its prompt writes out what it needs from them. Its one GitHub tool, `get_file_contents`, can read any repo the token reaches (V3 can't limit arguments): the prompt limits it to the config's release management repo, ref, and deploy list folder, and the verifier rejects any other path. The agent writes nothing: `blue-kc-orchestrator` stores its report in the priority queue artifact, which is the only store and the lock (`status: running since <t>`), and sets the Jira priority of verified bucket 1 to 3 rows in step 7b (starting in `dry-run`, at most 10 per run, never over a person's value). The queue also runs on request from a dashboard or Slack chat message. This repo creates no cron for it: the user adds the cron by hand after the README smoke tests. Details: [docs/agent-design.md](docs/agent-design.md#blue-kc-priority).
- `blue-kc-release-review` follows the `pre-release-review` and `post-release-review` skills, which are private workspace skills in the workspace repo's `.kiro/skills/`, not in this repo. Never copy their content, cluster contexts, AWS profiles, account or registry IDs, dashboard IDs, repo names, or people's names into the agent, docs, or tests: use placeholders such as `<workspace repo>`, `<ctx>`, and `<profile>`, and synthetic test values such as `ctx-a`, `prof-a`, `r1`, `BLUE-1`, and `o/r`. `blue-kc-orchestrator` starts it with `cwd` set to the workspace repo, so the skills load from there. Its V2 shell regexes are the real gate. Never widen its writes to all of `/tmp/BLUE-*/**`: a written `.git/config` or `.git` file in `wt/`, `infra/`, or a parent folder makes an allowed `git -C` command run a program, and macOS paths are case-insensitive, so the allow names only `drafts/**`, `manifest.txt`, and `deployed.tsv`. Never widen its reads back to `~/**`: a deny list can't cover what a home folder holds, so reads are an allow list, and its workspace globs (`~/**/.kiro/skills/**`, `~/**/repos/**`, `~/**/AGENTS.md`) must not name the workspace folder or a private repo. Details: [docs/agent-design.md](docs/agent-design.md#blue-kc-release-review).
- Kiro doesn't reload a change that only touches an agent's `resources` files in a running session. Restart the session after editing `agents/prompts/blue-kc-pipeline.md`.
- The pipeline lives only in `agents/prompts/blue-kc-pipeline.md`, which only `blue-kc-orchestrator` lists in `resources`. Don't move it into `steering/`: every agent loads `~/.kiro/steering/**/*.md`, so the stage agents would pick it up too.
- Every agent file carries both V2 `toolsSettings` (read by Kiro CLI V2 and KiroCrew's gate) and V3 `permissions.rules`. Change both together. Write one command per `allowedCommands` entry: KiroCrew enforces shell limits only through `denyByDefault: true` plus `allowedCommands`. Run `kiro-cli agent upgrade <copy of agents/> --dry-run` only against a copy, never against `agents/` or `~/.kiro/agents`. The exceptions (V3-only deny rules) and the reasoning are in [docs/agent-design.md](docs/agent-design.md#kiro-cli-v2-and-v3-settings).
- `blue` and `blue-planner` are plain Kiro CLI agents, not KiroCrew agents: no `crew` block, no `spawn_run`, no verdict lines. Only `blue-kc*` run under KiroCrew, and only `blue-kc-orchestrator` delegates. `blue-planner` deliberately duplicates its tool, shell, and V3 lists instead of sharing them with `blue-kc-planner`, so edit each file on its own. Its V3 rules must stay read-only: no `fs_write` allow, an `fs_write` deny, no build, test, `rg`, or scanner shell commands, a shell deny on `*` that excludes only its allow list, a shell deny on output redirection, command substitution, a lone `&`, newlines, and `(` for zsh process substitution and glob qualifiers (the V2 regexes reject the same characters), a shell deny on `--out`, quotes, backslashes, `$`, and `{` in `git diff`, `git log`, and `git show` (their V2 regexes are the publisher's word-level regex, so a quoted argument or a `HEAD@{u}` revision is denied, and `--oneline` and `--format=%h` still work), and no `code` tool, because its rename and format write files (`tests/agents.sh` checks all of this). `blue` has full access by the user's decision and no deny rules, so don't add any. Both carry the same `agentSpawn` hook. Reasons: [docs/agent-design.md](docs/agent-design.md#blue-and-blue-planner).
- The `blue-kc-dev` V3 denies block the direct `git push`, `gh pr create`, and `gh pr merge` commands and the listed GitHub write tools. They are not a complete lock: the known gaps are in [docs/agent-design.md](docs/agent-design.md#v3-only-deny-rules).
- `blue-kc-publisher` opens a PR with the exact `gh pr create ... --fill-first --body-file /tmp/pr-<repo>-<branch>.md` form and edits the description with `gh pr edit <n> --body-file /tmp/pr-<repo>-<branch>.md`; `blue-kc-orchestrator` writes the body file from PR facts and the publisher re-checks it. Without a body file path it falls back to the GitHub MCP `create_pull_request`, and it uses `update_pull_request` for title edits. Its rebase, branch-update, form-deferral, and public-text rules are in [docs/agent-design.md](docs/agent-design.md#blue-kc-publisher).
- V3 shell, web, and MCP patterns treat `*` as the only wildcard (see the [Kiro permissions docs](https://kiro.dev/docs/permissions)), so `?` and `[` are literal in V3 rules and the V2 regexes are the real gate. Details and the post-install smoke test: [docs/agent-design.md](docs/agent-design.md#v3-wildcards).
- `blue-kc-reviewer` may run the CodeRabbit CLI (`coderabbit review --agent`, `coderabbit auth status`), which uploads the diff to CodeRabbit, including another repo's diff through `--dir`. Its V2 regex allows only a fixed set of review flags, so `--config`, `-c`, and `--api-key` (which would upload a local file or pass a key) don't match. V3 can't whitelist flags, so a V3 deny on `*--config*`, `* -c*`, and `*--api-key*` backs it up. Login and logout aren't allowed. Details: [docs/agent-design.md](docs/agent-design.md#blue-kc-reviewer-and-the-coderabbit-cli).
- KiroCrew keeps its own generated copies of agent specs in `~/.kiro/crew/mcp-gateway/agents/` and appears to regenerate them at startup (unconfirmed). Restart KiroCrew after changing agents.
