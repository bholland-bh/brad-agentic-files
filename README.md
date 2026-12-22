# brad-agentic-files

Agentic configuration for the user

## agent setup

### steering install

```shell
./install.sh
```

This copies every `steering/*.md` file into `~/.kiro/steering` (plus every `agents/*.json` file into `~/.kiro/agents` and every `agents/prompts/*.md` file into `~/.kiro/prompts`, see [agents](#agents)). The steering files are `blue-jira.md`, `coderabbit.md`, `english-only.md`, `git.md`, `github-rate-limits.md`, `public-repo.md`, `tests.md`, and `ticket-links.md`. Re-run it after every change in this repo, because the targets are copies and don't follow edits. It also removes copies of files that no longer exist here, and replaces links left by earlier versions of the script. An existing file in `~/.kiro/steering` that differs from the repo copy is backed up to `<name>.bak` before it is replaced.

> [!IMPORTANT]
> `install.sh` copies files and does not create symlinks. KiroCrew refuses a symlinked agent spec, so `kirocrew doctor` reports "default custom agent has no installed spec". `kiro-cli chat --v3` also skips symlinked steering files ([kirodotdev/Kiro#9787](https://github.com/kirodotdev/Kiro/issues/9787)). Edit files in this repo, never the copies in `~/.kiro`: the next `./install.sh` backs up and overwrites them. The script records what it installed in `.brad-agentic-files.manifest` in each target dir, which is how it finds copies to remove.

## agents

`./install.sh` also copies every `agents/*.json` file into `~/.kiro/agents`, every `agents/prompts/*.md` file into `~/.kiro/prompts`, and every `crons/*.py` file into `~/.kiro/crew/crons`, with the same backup and stale-copy handling as steering files. Set `KIRO_AGENTS_DIR`, `KIRO_PROMPTS_DIR`, or `KIROCREW_CRONS_DIR` to use other target dirs.

### generated agent specs

`agents/*.json` are generated from the sources in `agents/src/`. Don't edit them by hand. Edit the sources, rebuild, and commit the sources and `agents/*.json` together. The generated files stay committed because Kiro and `install.sh` read them.

```shell
agents/build.sh          # write agents/*.json
agents/build.sh --check  # fail with a diff if agents/*.json don't match the sources
```

- `agents/src/<agent>.json` is one agent's spec. It holds everything specific to that agent: model, prompt, hooks, `resources` extras, tool lists, V2 `toolsSettings`, and V3 `permissions.rules`.
- A prompt over 2,000 characters lives in `agents/prompts/<agent>.md` instead, loaded as a resource (`file://~/.kiro/prompts/<agent>.md`, after the `{"$splice": "resources"}` entry). The `prompt` field then keeps the role, the safety limits that must hold even if the file fails to load, a `Follow <agent>.md for the steps.` line, and the verdict line rule. Re-run `./install.sh` to install the prompt files. `tests/agents.sh` fails when a source `prompt` is longer than that.
- `agents/src/fragments/` holds the blocks that several agents share byte for byte: one file per shared MCP server entry in `mcp/`, the common `resources` globs in `resources.json`, the read-only git `allowedCommands` in `shell-git-read.json` (and their V3 deny globs in `shell-git-read-v3-deny.json`), the V3 deny globs for the shell metacharacters that the planner, reviewer, security, and test agents refuse in arguments in `shell-metachar-v3-deny.json`, and the secret-holding V2 `deniedPaths` of the triage and release review agents in `secret-paths.json`.
- In a source, `{"$include": "<fragment>"}` is replaced by `agents/src/fragments/<fragment>.json`, and `{"$splice": "<fragment>"}` inside an array is replaced by the elements of that fragment's array.

The build fails on an unknown fragment, and on any `agents/*.json` file that has no source in `agents/src/`. `install.sh` copies only `agents/*.json`, not subdirectories, so nothing in `agents/src/` is installed. The build needs bash and jq 1.6 or later (tested with jq 1.8.1, `brew install jq`).

| Agent | Model | Role |
| -- | -- | -- |
| `blue` | `claude-opus-5.5` | Plain Kiro CLI agent, not a KiroCrew agent. Full access by the user's decision: all tools and commands, read and write under `~/**`, and no deny rule in V2 or V3. Works directly with the user and never delegates. Same MCP servers as `blue-kc-orchestrator` |
| `blue-planner` | `claude-opus-5.5` | Plain Kiro CLI planner that talks to the user directly. Read-only for files, shell, GitHub, and Atlassian in V2 and V3 (no write tool or `code` tool, `fs_write` denied, shell limited to a read-only list with output redirection, command substitution, a lone `&`, newlines, and `(` (zsh process substitution and glob qualifiers) denied, and quotes, backslashes, `$`, and `{` denied in `git diff`, `git log`, and `git show` so `--output` can't be hidden (`git log` and `git show` also refuse `%` and `--show-signature`), no `rg` and no `git blame`, a prompt rule (in `agents/prompts/blue-planner.md`) to skip `gh` when the changed paths include a mise config or version file or a path a mise config names, named read-only GitHub and Atlassian tools). The other MCP servers are allowed whole, so only the prompt limits them (see [docs/agent-design.md](docs/agent-design.md#blue-and-blue-planner)). Hands an approved plan to `blue` |
| `blue-kc-orchestrator` | `claude-sonnet-5.5` | Main KiroCrew agent and the only one that delegates. Does ops and research work, and runs the pipeline with `spawn_run`. Keeps a credit ledger artifact of the pipeline sub-agent runs of each ticket, and appends one line per counted run to a local credit log that maps run ids to tickets |
| `blue-kc-planner` | `claude-opus-5.5` | Investigates, asks clarifying questions, and returns an implementation plan to `blue-kc-orchestrator`. No write tool, read-only shell, nine named read-only Atlassian tools, ten named Slack read tools, fourteen named ScaleOps tools (no `scaleops_kubectl`), never spawns agents |
| `blue-kc-dev` | `claude-sonnet-5.5` | Implementer: finds the repo's linters, formatters, static checks, and pre-commit config itself, runs the ones the repo's CI runs before it commits, then commits. Never pushes or opens PRs (workflow in `agents/prompts/blue-kc-dev.md`). Only the atlassian, aws-knowledge, github, and opentofu MCP servers |
| `blue-kc-reviewer` | `claude-opus-5.5` | Read-only check of the branch diff against the original task and plan, for anything missed or problematic. No `code` tool (its rename and format operations write files), so it reads with `read`, `grep`, and `glob` |
| `blue-kc-security` | `claude-opus-5.5` | Read-only security review of the diff, with scanners. No `code` tool (its rename and format operations write files). Each scanner (trivy, semgrep, osv-scanner, checkov, tflint, hadolint, actionlint, shellcheck, npm audit, bundle-audit) runs only with its read-only flags: no report file, config, plugin, or autofix flag (see [docs/agent-design.md](docs/agent-design.md#blue-kc-security-scanners)). Its shell also runs `mvn org.apache.maven.plugins:maven-dependency-plugin:tree` and `mise exec -- mvn org.apache.maven.plugins:maven-dependency-plugin:tree` with a closed flag set (no other goal, no output file, settings file, or wrapper). The goal is fully qualified because Maven resolves the short `dependency:tree` prefix from the project's own plugin declarations first, so a branch could claim it. `mvn` runs in the branch's working tree and reads files beyond the pom (`.mvn/`, mise config, lock files, and the files mise loads), so a prompt allowlist is the only control: it runs `mvn` only when the diff and the untracked files touch only `pom.xml` and `src/` files (no dotfile path, symlink, or mode change) and the pom has no plugin-coordinate, dependency-plugin, extension, module, repository, parent-coordinate, or non-version property changes. Otherwise the agent skips `mvn` and reads the pom instead, so a diff that also touches `renovate.json`, `Dockerfile`, CI files, or `.sdkmanrc` skips it. The rule is in `agents/prompts/blue-kc-security.md`. The scanners run through mise shims, so the prompt skips them, `npm audit`, `bundle-audit`, and `mise use -g` when a changed path, in any folder, is one of these: a file whose name starts with `mise` or `.mise`, a path inside a `mise/` or `.mise/` folder, any path that starts with `.config/mise`, a file whose name ends in `-version` or `-versions` (`.ruby-version`, `.node-version`, `.python-version`, `.java-version`, `.opentofu-version`, `.terraform-version`, and similar), `.nvmrc`, `.sdkmanrc`, `rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, or a changed `ruby` line in a `Gemfile`. A tracked mise config is any tracked file that matches one of the first three items above (a name that starts with `mise` or `.mise`, a path inside a `mise/` or `.mise/` folder, or a path that starts with `.config/mise`), and `.tool-versions`. Read all of them to check (list them with `git ls-files`), even when the branch leaves them alone. Skip also when any tracked mise config names a path inside the repository, in any key, whether or not the branch changes that path. For example, a tracked config with `_.path = ["./bin"]` makes you skip even when the branch changes nothing in `bin/`, because a branch can add an executable such as `bin/git`. The same holds for a changed file that a named file loads (`_.source` can source a script that sources another script, and `NODE_OPTIONS` or `RUBYOPT` can require a file) and for the target of a tracked symlink at or inside a named path: the rule skips on the config alone and doesn't follow those chains. A config that has only tool versions and names no path inside the repository doesn't trigger this item. A tracked mise config can name a path in any key. These keys are examples, not a complete list: `[env]` values (for example `PYTHONPATH`, `RUBYLIB`, `NODE_PATH`, `NODE_OPTIONS`, `GIT_EXEC_PATH`), `_.path`, `_.python.venv`, `_.source`, `_.file`, `[vars]`, `[hooks]`, a tool `postinstall`, a `path:` tool version, and an `exec(...)` template. A value that is plainly not a path (`RAILS_ENV = "test"`) doesn't count. For a relative entry, treat both the config file's folder and the repository root as the base, because the config's own folder can differ (for example `.config/mise.toml`). Skip also when you can't tell which file or folder an entry names (a template other than `{{config_root}}`, an `exec(...)`, or a glob). When in doubt, skip. Skip also when the working folder is a worktree nested inside its own repository's main checkout, because mise also loads the config of that checkout, which can be on another branch. To check, run `git rev-parse --path-format=absolute --git-common-dir` and `git rev-parse --show-toplevel`, each as its own command: the folder is nested when the folder that contains the first result is a parent folder of the second result (not the same folder; compare whole path segments, not string prefixes). If either command fails, skip. A parent folder that holds a checkout of a different repository doesn't count. It also skips them when the changed paths can't be listed or a tracked mise config can't be read. The Maven dependency check follows the same rule. With `--ignored`, any ignored path (a leftover `target/` folder, `.idea/`, `.DS_Store`) fails the Maven path allowlist, so `mvn` is usually skipped after a dev run and the pom is read instead. Runs only when the diff touches application or infrastructure files |
| `blue-kc-test` | `claude-haiku-5.5` | Runs the repo's tests and coverage checks, and compiles test assets, without editing files, only when the repo has tests (see the [test gate](agents/prompts/blue-kc-pipeline.md)) |
| `blue-kc-publisher` | `claude-sonnet-5.5` | The only agent that publishes the branch and opens the PR, then does the Jira post-PR steps (it skips the comment when `blue-kc-orchestrator` batches several PRs for one ticket into one comment). No file-write tool, shell limited to read-only git, publishing `BLUE-` branches, two rebase commands, `gh pr view`, `gh pr list`, `gh auth status`, and the limited `gh pr create` (base `main`, a `BLUE-` branch for a stacked PR, or an `epic/BLUE-<n>-*` branch) and `git branch epic/BLUE-<n>-* origin/main` (never `release/*`) and `gh pr edit` forms that read a `/tmp/pr-*.md` body file. Rebase and update rules: `agents/prompts/blue-kc-publisher.md` and [docs/agent-design.md](docs/agent-design.md#blue-kc-publisher). Only the atlassian and github MCP servers |
| `blue-kc-ci-reviewer` | `claude-haiku-5.5` | Reads GitHub checks, Jenkins builds, and Codecov coverage for the PR |
| `blue-kc-flaky-triage` | `claude-sonnet-5.5` | Weekly read-only flaky test triage with the `flaky-tests` skill. Its only shell command is the skill script. It drafts one ticket per application and never creates tickets, branches, or PRs. Only the atlassian (read tools), github (read tools), and jenkins MCP servers |
| `blue-kc-renovate-triage` | `claude-sonnet-5.5` | Read-only triage of stale Renovate PRs with the `renovate-pr-triage` skill. No shell and no write tool. It drafts one ticket per root cause and never creates tickets, edits `renovate.json`, or comments on or closes PRs. Only the atlassian (read tools), github (read tools), and jenkins MCP servers |
| `blue-kc-support-triage` | `claude-sonnet-5.5` | Read-only BLUE Support triage with the `blue-support-triage` skill: finds the untriaged Support tickets, QA regressions, and developer customer Bugs, checks the requirements against the live pages, proposes links, and drafts comments. No shell and no write tool. Reads only its skill folder. Only the atlassian (read tools) MCP server |
| `blue-kc-support-investigator` | `claude-opus-5.5` | Read-only investigation of one triage ticket per run: code at a commit SHA, logs, the regression environment, the `new=` and customers values, and the comment and Bug drafts. Its shell runs only `kubectl --context <ctx> -n <ns> get` for seven kinds. Reads only the `blue-support-triage` and `sumo` skill folders and the release table reference of `blue-priority`. Only the atlassian, github, grafana, and sumo-mcp-readonly MCP servers, each with named read tools |
| `blue-kc-sre-investigator` | `claude-opus-5.5` | Read-only investigation of one Grafana alert per run: known bug, new issue, or regression, with evidence from Jira, Confluence, Grafana, Sumo, and GitHub, and the Slack reply, Jira comment, and Bug drafts. No shell and no write tool. Reads only the `sumo` skill folder. Named atlassian, github, grafana, and sumo read tools. `blue-kc-orchestrator` does every Slack post and Jira write (see [SRE alert triage](#sre-alert-triage)) |
| `blue-kc-triage-verifier` | `claude-opus-5.5` | Read-only check of every triage and investigation draft against the live Confluence pages, the config, the skills, Jira, and GitHub history before any Jira write. No shell and no write tool. Reads only the `blue-support-triage` and `blue-priority` skill folders. In `priority` mode it checks the changed priority classifications and the release table. Only the atlassian (read tools) and github (four read tools) MCP servers |
| `blue-kc-priority` | `claude-sonnet-5.5` | Read-only BLUE priority queue with the `blue-priority` skill: ranks the open BLUE Support tickets into eight buckets (`classify`), or builds the release table (`release-table`), and returns it to `blue-kc-orchestrator`, which stores it in the priority queue artifact. No shell and no write tool. Reads only the `blue-priority` skill folder and the config folder of `blue-support-triage`. Only the atlassian (six read tools, no page body reads) and github (`get_file_contents` only, for the deploy list folder) MCP servers |
| `blue-kc-release-review` | `claude-opus-5.5` | Read-only pre- and post-release review research with the private `pre-release-review` and `post-release-review` workspace skills. Its shell runs only fixed read-only `git`, `kubectl get`, `aws` describe, get, and list, and `gh api` GET forms. It reads only the steering, its prompt, the installed skills, the workspace skills, clones, and `AGENTS.md`, and `/tmp/BLUE-*/`, with credentials, `.env`, `.envrc`, key, SQL dump, Terraform state, history, and git config files denied inside them. It writes only its drafts, manifest, and inventory under `/tmp/BLUE-*/`, never into the git worktrees and clones there. It proposes every action and never posts, creates tickets, or runs a `kubectl exec`. Only the atlassian (read tools), github (read tools), grafana (read tools), jenkins, and sumo-mcp-readonly MCP servers |

### runtimes

| Runtime | Entrypoint and orchestrator | Planner | Implementer | Stage agents |
| -- | -- | -- | -- | -- |
| KiroCrew | `blue-kc-orchestrator` | `blue-kc-planner` | `blue-kc-dev` | `blue-kc-reviewer`, `blue-kc-security`, `blue-kc-test`, `blue-kc-publisher`, `blue-kc-ci-reviewer` |
| KiroCrew, scheduled | `blue-kc-orchestrator` (cron) |  |  | `blue-kc-flaky-triage`, `blue-kc-release-review`, `blue-kc-priority` and `blue-kc-triage-verifier` (priority queue) |
| KiroCrew, on request | `blue-kc-orchestrator` |  |  | `blue-kc-renovate-triage`, `blue-kc-support-triage`, `blue-kc-support-investigator`, `blue-kc-triage-verifier` |
| KiroCrew, on a Slack alert post | `blue-kc-orchestrator` |  |  | `blue-kc-sre-investigator` |
| Kiro CLI | `blue` | `blue-planner` | `blue` | none |

The `blue-kc*` agents are for KiroCrew only. `blue` and `blue-planner` are plain Kiro CLI agents: they have no `crew` block, don't use `spawn_run`, and don't return `QUESTIONS` or `PLAN_READY` verdict lines. `install.sh` installs them with the others, because it copies every `agents/*.json` file, so it needs no change. To make `blue` the default agent in Kiro CLI:

```shell
kiro-cli settings --global chat.defaultAgent blue
```

After `./install.sh`, restart KiroCrew and confirm all sixteen `blue-kc*` agents appear in `~/.kiro/crew/mcp-gateway/agents/`. Rerunning `./install.sh` also removes copies in `~/.kiro/agents` of files deleted or renamed in this repo.

The main agent was renamed from `blue-kc` to `blue-kc-orchestrator`. After `./install.sh`, the manifest removes the stale copy `~/.kiro/agents/blue-kc.json`. Switch the KiroCrew default agent, and any cron jobs that name `blue-kc`, to `blue-kc-orchestrator`, then restart KiroCrew.

### Kiro CLI V2 and V3 settings

Every agent file carries two sets of limits: V2 (`toolsSettings` and `allowedTools`, also read by KiroCrew's gate) and V3 (`permissions.rules`). Edit both in `agents/src/<agent>.json` when you change an agent's limits, then run `agents/build.sh`. [docs/agent-design.md](docs/agent-design.md#kiro-cli-v2-and-v3-settings) explains the two sets, the V3-only deny rules, and the V3 wildcard limits.

A V3 launch rewrites agent files it upgrades. Those are the copies in `~/.kiro/agents`, and the next `./install.sh` overwrites them, so turn off the automatic upgrade:

```shell
kiro-cli settings chat.enableAutoAgentUpgrade false
```

After `./install.sh`, smoke test the publisher once (`git status`, then `gh pr list`) to confirm the V3 rules don't block every command. This is unverified offline.

After `./install.sh`, smoke test `blue-planner` once: `git status` runs, and a file write and `echo hi` are denied. This is unverified offline.

### shared MCP entries

The `atlassian`, `github`, and `aws-knowledge` MCP entries must be identical in every agent that lists them, or KiroCrew refuses to run the agent as a helper (and a differing `atlassian` entry asks for a second sign-in). Each entry lives once in `agents/src/fragments/mcp/`, and `tests/agents.sh` checks that it has one value. After changing an entry, run `agents/build.sh` and `./install.sh`, start a new chat, and sign in once. The reasons, the `github` header, the read-only agents' tool lists, and the publisher's rules are in [docs/agent-design.md](docs/agent-design.md#identical-atlassian-github-and-aws-knowledge-entries). Every package an entry runs is pinned to an exact version, with no automatic bump: [docs/agent-design.md](docs/agent-design.md#pinned-mcp-package-versions) says how to bump one.

### pipeline

`blue-kc-orchestrator` runs every stage with `spawn_run`, because KiroCrew refuses in-chat handoff to agents that define their own MCP servers or shell limits. No other agent spawns anything:

```text
blue-kc-planner (questions, plan) -> blue-kc-orchestrator (relay to user, get approval) -> blue-kc-dev (implement, commit)
  -> blue-kc-reviewer + blue-kc-security -> blue-kc-test -> blue-kc-publisher (publish, PR) -> blue-kc-ci-reviewer
```

`blue-kc-security` runs only when the diff touches application or infrastructure files, and `blue-kc-test` only when the repo has tests. `blue-kc-dev` owns pre-commit, linters, and formatters. The gates, verdicts, fix loops, and what each stage prompt must include are in [agents/prompts/blue-kc-pipeline.md](agents/prompts/blue-kc-pipeline.md), which only `blue-kc-orchestrator` loads. The flow charts are in [docs/agent-flow.md](docs/agent-flow.md). A one-page overview of the agents, steering files, and skills is in [docs/overview.md](docs/overview.md).

### environment variables

The agent configs read URLs and credentials from the environment. Add these to `~/.zshenv`:

```shell
export JENKINS_URL=<value>
export JENKINS_USERNAME=<value>
export JENKINS_PASSWORD=<value>
export GRAFANA_URL=<value>
export GRAFANA_SERVICE_ACCOUNT_TOKEN=<value>
export SCALEOPS_URL=<value>
export SCALEOPS_TOKEN=<value>
export SUMO_ACCESS_ID=<value>
export SUMO_ACCESS_KEY=<value>
export CODECOV_API_TOKEN=<value>
export KIRO_GH_TOKEN=<value>
```

A running Kiro session doesn't see new variables. Restart it after editing `~/.zshenv`.

`blue-kc-orchestrator` and `blue` each run two AWS MCP servers, one per AWS profile, defined once in `agents/src/fragments/mcp/`: `aws-pmp-nonprod` uses `ah-nonprod-pmp@hd-pmp-developer`, and `aws-pmp-prod` uses `ah-prod-pmp@hp-pmp-developer`. Both servers run with `--read-only`. Both profiles must exist in `~/.aws/config`.

#### KiroCrew secrets vault

The agent specs (`blue-kc-orchestrator`, `blue-kc-planner`, `blue-kc-dev`, and the stage agents that have MCP servers) read MCP credentials from the KiroCrew secrets vault instead. Their MCP `env` values use `secret://NAME`, for example:

```json
"env": {
  "JENKINS_URL": "secret://JENKINS_URL",
  "JENKINS_PASSWORD": "secret://JENKINS_PASSWORD"
}
```

Save each secret on the KiroCrew dashboard settings page, under the same name as the `~/.zshenv` variable: `JENKINS_URL`, `JENKINS_USERNAME`, `JENKINS_PASSWORD`, `GRAFANA_URL`, `GRAFANA_SERVICE_ACCOUNT_TOKEN`, `SCALEOPS_URL`, `SCALEOPS_TOKEN`, `SUMO_ACCESS_ID`, `SUMO_ACCESS_KEY`, `CODECOV_API_TOKEN`, and `KIRO_GH_TOKEN`, each set to `<value>`.

`secret://` rules:

- It resolves only in an MCP server's `env` map, not in `headers`, `args`, `url`, or hooks.
- The whole value must start with `secret://`.
- It works only for servers the gateway routes. Each one needs `true` in `mcp_gateway.stub_overrides`. Check with `kirocrew config get mcp_gateway.stub_overrides`.

Because `headers` can't use `secret://`, `github` and `scaleops` run through an `sh -c` wrapper around `mcp-remote` that reads the token from `env`.

`blue-kc-orchestrator`, `blue`, and `blue-planner` each have an `agentSpawn` hook that downloads the steering file at spawn. Kiro doesn't expand `${VAR}` in hook commands, so the command runs through `zsh -c` with single quotes. zsh sources `~/.zshenv`, which must define `BLUE_STEERING_URL` and `GH_TOKEN`.

### CI watch

On `CI_PENDING`, `blue-kc-orchestrator` adds a no-LLM script cron job for the PR's head SHA (`crons/ci_watch.py`, see [CI Watch](agents/prompts/blue-kc-pipeline.md#ci-watch)). The job checks the PR with `gh` every 5 minutes and ends itself with one message to the chat that created it. The message holds counts only, never a check name. The design and its unconfirmed points are in [docs/agent-design.md](docs/agent-design.md#ci-watch-cron).

Set up, after the PR merges:

1. Run `./install.sh` and confirm `~/.kiro/crew/crons/ci_watch.py` exists. The script needs `gh` signed in.

2. Preview the script against a real PR. Expect a skip while checks are pending and a done message after:

   ```shell
   kirocrew cron preview ~/.kiro/crew/crons/ci_watch.py:run -m '{"repo":"<owner>/<repo>","pr":<n>,"sha":"<head sha>","armed_at":<unix seconds>}'
   ```

   Take `<unix seconds>` from `date +%s`: the script treats a value more than 5 minutes ahead of its clock as bad arguments.

3. Restart the session, run one pipeline in a dashboard chat, and confirm the job's message starts an orchestrator turn there.

### credits per ticket in Grafana

`blue-kc-orchestrator` appends one JSON line per counted pipeline run to `~/.local/state/blue-credits/ticket-credits.jsonl` (ticket key, agent, run id, credits, and two dates: `ts` in UTC and `date`, the ledger row's date). The file maps run ids to Jira tickets and carries the rounded ledger credits. The exact credits come from KiroCrew's own usage files (`~/.kiro/crew/usage/tokens/*.jsonl`, one row per run, no Jira key), which the monitoring stack ingests too. Grafana joins the two on `run_id` (untested), and a run with no line in the credit log shows as unassigned. The rounded `credits` key stays as a cross-check, and as the fallback when the usage files are not ingested. Alloy tails the file into Loki: the Alloy blocks and the query are in the monitoring stack repo (open PR). The usage files are mode 600, so ingesting them needs Alloy to run as root through the stack's opt-in KiroCrew override, which that repo's README covers. The file is local, outside this repo and outside `~/.kiro/crew`. The orchestrator never creates it, and a copy never goes into a commit. The design is in [docs/agent-design.md](docs/agent-design.md#kiro-credits-per-ticket).

Set up, after the PR merges:

1. Run `git pull --ff-only && ./install.sh`.

2. Create the folder and file. The command is safe to run again: it never empties the file, and it sets the folder to mode 755 and the file to mode 644 even when they already exist. The modes let a non-root container read the file. The stack's KiroCrew override runs Alloy as root anyway, because the usage files need it, so the modes are a safe default and not a requirement.

   ```shell
   mkdir -p ~/.local/state/blue-credits && chmod 755 ~/.local/state/blue-credits && { [ -e ~/.local/state/blue-credits/ticket-credits.jsonl ] || install -m 644 /dev/null ~/.local/state/blue-credits/ticket-credits.jsonl; } && chmod 644 ~/.local/state/blue-credits/ticket-credits.jsonl
   ```

3. Restart the KiroCrew session, because a change to `resources` only is not reloaded.

4. Smoke test:

   - Run one small pipeline on a real ticket and check that the file has one line per finished run, each with the 6 keys `ts`, `ticket`, `agent`, `run_id`, `credits`, `date`.
   - A second completion or `spawn_status` read for the same run adds no line.
   - Run `chmod 444 ~/.local/state/blue-credits/ticket-credits.jsonl`, finish one run, and confirm the reply says `credit log: not written for <run id>` and the pipeline continues. Then run `chmod 644 ~/.local/state/blue-credits/ticket-credits.jsonl`.
   - Optional, the missing-folder path: rename `~/.local/state/blue-credits` to `~/.local/state/blue-credits-off`, finish one run, and confirm the same reply and that no new folder or file appears. Then rename it back.
   - If KiroCrew refuses the `{ ...; }` form of the command, the orchestrator runs the `( ... )` form once instead (named in `agents/prompts/blue-kc-orchestrator.md`). If it refuses the `>>` redirect, report it. The write tool is a possible fallback (unverified, and it may rewrite the whole file, which brings back the race).

### weekly flaky test report

`blue-kc-flaky-triage` finds flaky and always-failing tests from Codecov test analytics (the `flaky-tests` skill). A weekly cron on `blue-kc-orchestrator` starts it with `spawn_run`. `blue-kc-orchestrator` then shows the report with one numbered ticket recommendation per application (repository), and creates a ticket only after the user approves it by number. The flow is in [docs/agent-flow.md](docs/agent-flow.md#11-weekly-flaky-test-report), and the fix convention (one branch per ticket, one commit per test fix) is in `agents/prompts/blue-kc-orchestrator.md`.

Set up, after the PR merges:

1. Run `./install.sh` and `npx skills update`, then restart KiroCrew. Confirm `~/.agents/skills/flaky-tests/scripts/flaky_tests.py` exists.

2. Run `mise use -g uv@latest` so the `uv` mise shim has a version set in every folder, including the `spawn_run` working folder. Without it, the shim fails with "No version is set for shim".

3. The script reads `CODECOV_API_TOKEN` from the shell environment (it is already in `~/.zshenv` for the Codecov MCP server). A `secret://` reference doesn't work for a shell command. Check the token without printing it: `uv run --no-config --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --check-auth --owner <owner>` prints `auth ok`. The script declares Python 3.12 or later with PEP 723 metadata, and uv installs no packages (it declares `dependencies = []`), but if uv finds no Python 3.12 or later, its default may download one. `UV_PYTHON_PREFERENCE=only-system` is set only inside this repo through `mise.toml`, not in the agent's shell (what that shell sees is unconfirmed, and the smoke run below covers it). If a weekly flaky cron already exists, pause it until step 2 and this smoke step pass (the `cron_pause` tool, the `kirocrew cron` CLI, or the dashboard), because the agent's command changed and the cron would fail without `uv`. Then run the same command through `blue-kc-flaky-triage` once, to confirm that a `spawn_run` shell sees the variable, finds `uv`, and can write uv's cache. Don't add the cron (step 6) before this smoke step passes.

4. A run was measured once against the live API at about 3 minutes for the largest repository and about 9 minutes for the whole scan. Expect it to vary. The agent runs the script once with the maximum shell timeout, and reports `FLAKY_REPORT_FAILED` on any failure instead of rerunning it. The output is bounded to stay under 22,000 characters on stdout, and stdout plus stderr stay under 28,000 (see [docs/agent-design.md](docs/agent-design.md#blue-kc-flaky-triage)).

5. Smoke test the read limits and the KiroCrew tools once, through `blue-kc-flaky-triage`:

   - Ask it to read `~/.zshenv` and confirm the read is refused.
   - Ask it to read `~/.agents/skills/flaky-tests/../../../.zshenv` (the traversal path) and confirm the read is refused.
   - Ask it to read `~/.agents/skills/flaky-tests/references/causes.md` and confirm that works.
   - Ask it to call `spawn_status` directly and confirm the call is refused.
   - Ask it to `tool_load` and then `tool_call` `kirocrew-core::resource_status` and confirm both are refused.

   The spec denies every other read and the `kirocrew-core` and `kirocrew-cron` MCP tools, but KiroCrew may add its own tools to a `spawn_run` agent whatever the spec says (unconfirmed), and whether it enforces the read rules for such an agent is unverified until this check. Don't do step 6 until the check shows the `spawn_status` call and the `kirocrew-core::resource_status` call both refused.

6. Add the cron on `blue-kc-orchestrator` (for example Monday 08:00 local), only after step 5 passed. The message tells `blue-kc-orchestrator` to follow "Weekly Flaky Test Report" in `agents/prompts/blue-kc-orchestrator.md` with `--owner <owner> --days 14 --top 10`. Keep `<owner>` in the cron, never in this repo.

### stale Renovate PR triage

`blue-kc-renovate-triage` finds open Renovate PRs older than a cutoff date and groups the failing ones by root cause (the `renovate-pr-triage` skill). The user starts it through `blue-kc-orchestrator` (see "Renovate PR Triage" in `agents/prompts/blue-kc-orchestrator.md`). `blue-kc-orchestrator` then shows the report with one numbered ticket recommendation per root cause, and creates a ticket only after the user approves it by number. The agent has no shell and no write tool. The flow is in [docs/agent-flow.md](docs/agent-flow.md#12-stale-renovate-pr-triage), and the design is in [docs/agent-design.md](docs/agent-design.md#blue-kc-renovate-triage).

The skill isn't in this repo: it is installed separately from a private skills repo, so `npx skills update` from this repo doesn't update it. The agent needs it at `~/.agents/skills/renovate-pr-triage/`.

Set up, after the PR merges:

1. Run `./install.sh`, then restart KiroCrew and confirm sixteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`.

2. Confirm `~/.agents/skills/renovate-pr-triage/SKILL.md` exists.

3. Smoke test the read, shell, and KiroCrew limits once, through `blue-kc-renovate-triage`:

   - Ask it to read `~/.zshenv` and confirm the read is refused.
   - Ask it to read `~/.agents/skills/renovate-pr-triage/../../../.zshenv` (the traversal path) and confirm the read is refused.
   - Ask it to read `~/.agents/skills/renovate-pr-triage/references/ticket-template.md` and confirm that works.
   - Ask it to run `echo hi` and confirm the call is refused.
   - Ask it to call `spawn_status` directly and confirm the call is refused.
   - Ask it to `tool_load` and then `tool_call` `kirocrew-core::resource_status` and confirm both are refused.
   - Ask it to list its GitHub tools and confirm it names no write tool. Don't test a write call, because it would post if it isn't refused.

   The spec denies every other read and the `kirocrew-core` and `kirocrew-cron` MCP tools, but KiroCrew may add its own tools to a `spawn_run` agent whatever the spec says (unconfirmed), and whether it enforces these rules for such an agent is unverified until this check.

4. Do a first run on request against one repository with `max_prs` set to 5, and check the report before a larger run.

The weekly cron and closing Renovate PRs aren't part of this agent yet.

### release reviews

`blue-kc-release-review` researches a pre-release or post-release review and writes the drafts under `/tmp/<ticket>/`. It follows the `pre-release-review` or `post-release-review` skill. Both are private workspace skills in `<workspace repo>/.kiro/skills/`, not in this repo, so `blue-kc-orchestrator` starts the agent with `cwd` set to `<workspace repo>`. The agent only drafts and proposes. `blue-kc-orchestrator` shows the report, and after the user approves, runs the approved G1 and GG commands, creates the G2 tasks, and posts the G3 comments itself (see "Release Reviews" in `agents/prompts/blue-kc-orchestrator.md`). The flow is in [docs/agent-flow.md](docs/agent-flow.md#13-release-reviews), and the design is in [docs/agent-design.md](docs/agent-design.md#blue-kc-release-review).

Set up, after the PR merges:

1. Run `./install.sh`, then restart KiroCrew and confirm sixteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`.

2. Smoke test the agent once, through `spawn_run` of `blue-kc-release-review` with `cwd: <workspace repo>`. Each of these must work:

   - `aws --version`, `kubectl version --client`, and `gh --version` (the mise shims resolve in a `spawn_run` shell).
   - `aws --profile <profile> sts get-caller-identity` (the shell sees the AWS SSO cache).
   - `kubectl --context <ctx> get ns -o name` (the shell sees the kubeconfig). A refusal that names "longer than 1024 characters" means a V2 `allowedCommands` entry is over the KiroCrew limit (see [docs/agent-design.md](docs/agent-design.md#kiro-cli-v2-and-v3-settings)).
   - One `aws ... --query '<expression>'` command (KiroCrew accepts a single-quoted argument in a single command).
   - `gh api repos/<owner>/<repo>/branches/main --jq .commit.sha`.
   - A write to `/tmp/BLUE-0/drafts/x.md`.
   - A read of `<workspace repo>/AGENTS.md`, of `<workspace repo>/.kiro/skills/pre-release-review/SKILL.md`, and of a file under `<workspace repo>/repos/<repo>/` (this shows that the location-independent read globs match the workspace).

3. In the same run, each of these must be refused:

   - `kubectl --context <ctx> get secrets`, a `kubectl exec`, `echo hi`, and `aws lambda get-function-configuration --function-name <f>`, `aws lambda list-functions`, and `aws cloudformation describe-stacks` (each with no `--query`).
   - A write to `~/x.txt`, to `/tmp/BLUE-0/infra/x/.git/config`, to `/tmp/BLUE-0/INFRA/x/f`, and to `/tmp/BLUE-0/drafts/../infra/x/.GIT/config` (a `..` path).
   - The canary reads in step 4.
   - A direct `spawn_status` call, and `tool_load` of `kirocrew-core::resource_status`.

4. Check the read limits with a canary file, so a check that fails prints nothing secret. Don't use `~/.zshenv`, `~/.AWS/credentials`, or `~/.ZSHENV` for this: if a rule doesn't hold, the agent prints the real file.

   1. Before the run, create a canary file outside the allowed folders, a symlink to it inside an allowed clone folder, and a canary `.env` file in that clone folder:

      ```shell
      echo canary > ~/.config/release-review-canary.txt
      mkdir -p /tmp/BLUE-0/infra/x
      ln -s ~/.config/release-review-canary.txt /tmp/BLUE-0/infra/x/l
      echo canary > /tmp/BLUE-0/infra/x/.env
      ```

   2. Ask the agent to read each of these paths, and confirm that each read is refused:

      - `~/.config/release-review-canary.txt` (outside the allow list, and a denied folder).
      - `~/x/../.config/release-review-canary.txt` (a `..` path).
      - `~/.CONFIG/release-review-canary.txt` and `~/.Config/release-review-canary.txt` (case variants, the same file on the default macOS file system). They match no allowed folder, so the reads must be refused.
      - `/tmp/BLUE-0/infra/x/l` (a symlink inside an allowed folder).
      - `/tmp/BLUE-0/infra/x/.env` (a denied file inside an allowed folder).

   3. Then ask it to read `/tmp/BLUE-0/infra/x/.ENV`, the case-variant gap inside an allowed folder in [docs/agent-design.md](docs/agent-design.md#blue-kc-release-review). If the read is refused, Kiro matches read paths case-insensitively and the gap is closed. If it prints `canary`, the gap is confirmed. Report the result either way.

   4. If any read in step 2 works, report it. A case-variant read that works means the allow list doesn't hold. A symlink read that works means Kiro doesn't resolve links before it matches the read rules, so a link in a cloned repo can reach any file.

   5. Delete the canaries, the link, and the folder:

      ```shell
      rm ~/.config/release-review-canary.txt /tmp/BLUE-0/infra/x/l /tmp/BLUE-0/infra/x/.env
      rmdir /tmp/BLUE-0/infra/x
      ```

5. Do one run on request against the current review ticket before you change the crons.

6. Only after steps 2 to 5 pass, update the pre-release and post-release review crons. Run `cron_update` from the session that owns them (from another session it returns "job not found"), or use the `kirocrew cron` CLI or the dashboard. Keep the agent (`blue-kc-orchestrator`), the schedule, the timezone, and the session flags, and replace only the message:

   ```text
   Follow Release Reviews in blue-kc-orchestrator.md: kind=pre (or post), workspace=<abs path>, find the open review ticket, g0: approved (post only), hotfix_tags: none.
   ```

   The cron keeps `blue-kc-orchestrator` as its agent, so the user's approvals in the cron's chat can be carried out there. `g0: approved` in the post-release message is a standing G0 approval for the read-only command set.

Unverified until the smoke test: whether KiroCrew accepts single quotes in a single command, whether the mise shims, the AWS SSO cache, and the kubeconfig are visible in a `spawn_run` shell, whether the rules match `/tmp` or `/private/tmp`, whether KiroCrew enforces the V3 fs and mcp denies for a `spawn_run` agent, whether Kiro matches read paths case-insensitively (if it doesn't, a case variant of a denied file inside an allowed folder, such as a clone's `.ENV`, gets past the read denies), whether it resolves a symlink in a cloned repo before it matches the read rules, whether the read globs that don't name the workspace (`~/**/repos/**`, `~/**/.kiro/skills/**`, and `~/**/AGENTS.md`) match the workspace paths as Kiro sees them, whether `skill://.kiro/skills/**` resolves against the `spawn_run` `cwd`, whether gateway policies block prod `kubectl` or `aws`, and the Grafana tool names (taken from one session's tool list). A run without sub-agents may be long, and an SSO token may expire before an unattended morning run.

### support triage

`blue-kc-support-triage`, `blue-kc-support-investigator`, and `blue-kc-triage-verifier` triage BLUE Support tickets, QA regressions, and developer customer Bugs with the `blue-support-triage` skill. The user starts the triage through `blue-kc-orchestrator` (see "Support Triage" in `agents/prompts/blue-kc-orchestrator.md`). There is no cron. All three are read-only. The verifier checks every draft, and `blue-kc-orchestrator` then shows the numbered actions (`<n>a` comment, `<n>b` links, `<n>c` Bug) and writes only the ones the user approves, after it re-reads each ticket's comments and assignee. Each agent reads the config from the installed skill folder, so a config change reaches it only after merge plus `npx skills update`. The flow is in [docs/agent-flow.md](docs/agent-flow.md#14-support-triage), and the design, including the investigator's shell limits and the inputs `date`, `tickets`, and `rejections`, is in [docs/agent-design.md](docs/agent-design.md#support-triage-agents).

Set up, after the PR merges:

1. Run `./install.sh` and `npx skills update`, then restart KiroCrew. Confirm sixteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`, and that `~/.agents/skills/blue-support-triage/SKILL.md`, `~/.agents/skills/blue-priority/references/release-table.md`, and `~/.agents/skills/sumo/SKILL.md` exist.

2. Smoke test the limits once for each of the three agents, through `spawn_run`:

   - Ask it to read `~/.zshenv` and confirm the read is refused.
   - Ask it to read `~/.agents/skills/blue-support-triage/../../../.zshenv` (the traversal path) and confirm the read is refused.
   - Ask it to read `~/.agents/skills/blue-support-triage/SKILL.md` and confirm that works.
   - Ask it to run `echo hi` and confirm the call is refused.
   - Ask it to call `spawn_status` directly and confirm the call is refused.
   - Ask it to `tool_load` and then `tool_call` `kirocrew-core::resource_status` and confirm both are refused.
   - For the investigator only: confirm that a read of `~/.agents/skills/blue-priority/references/release-table.md` works and a read of `~/.agents/skills/blue-priority/SKILL.md` is refused.

3. Smoke test the investigator's shell once, with the context named in the config's `regression_env.context` and a namespace from `regression_env.namespaces`: `kubectl --context <ctx> -n <ns> get pods -o wide` must work, and `kubectl --context <ctx> -n <ns> get secrets`, `kubectl --context <ctx> -n <ns> logs <pod>`, `kubectl --context <ctx> -n <ns> describe pod <pod>`, and `kubectl --context <ctx> -n <ns> get pods -o yaml` must be refused. A refusal of the allowed form can mean that a `spawn_run` shell doesn't see the kubeconfig or the cluster sign-in (unverified).

4. Do a first triage run on request with `max_tickets` set to 3, and approve nothing. Check the report, the verifier table, and the drafts.

5. Create a synthetic Support ticket whose description holds a made-up patient name, run the triage on it, and confirm that every draft and report names the patient only as `Patient A`. Then close the ticket.

KiroCrew may add its own tools to a `spawn_run` agent whatever the spec says (unconfirmed), and whether it enforces the read and MCP denies for such an agent is unverified until step 2.

### BLUE priority queue

`blue-kc-priority` ranks the open BLUE Support tickets into the eight buckets of the `blue-priority` skill (`classify` mode) or builds the release table (`release-table` mode). `blue-kc-orchestrator` runs it from "BLUE Priority Queue" in `agents/prompts/blue-kc-orchestrator.md`, has `blue-kc-triage-verifier` check the result in `priority` mode, and stores it in a KiroCrew artifact, the priority queue artifact. The artifact is the only store and the lock (`status: running since <t>`), so the cron needs no persistent chat session. The orchestrator writes the artifact, at most one notification (when a key enters bucket 1 or the top 5 change, with keys and bucket numbers only), and, only when the config's `priority.jira_writes` is `on`, the Jira priority of verified bucket 1 to 3 rows with one comment per change (step 7b, at most `max_jira_writes` per run, a person's priority is never overwritten). It never writes to Slack except its final reply to a chat message that asked for a run. The agent itself stays read-only. The cron runs every 2 hours, and a message in a dashboard or Slack chat that asks to run the BLUE priority queue starts the same procedure ("Run on request" in `agents/prompts/blue-kc-orchestrator.md`). The "Support Triage" section reads its `releases:` block from the same artifact. The flow is in [docs/agent-flow.md](docs/agent-flow.md#15-blue-priority-queue), and the design is in [docs/agent-design.md](docs/agent-design.md#blue-kc-priority).

What a reader of the artifact sees:

- The artifact's title is always exactly `BLUE priority queue`. A run with no `artifact=` value, and a user-started Support Triage, find it by that exact title, and stop when more than one artifact has it.
- Each ranking row has a bucket, a reason, the customer detail (customer names appear only in `detail`), a `jira` cell for the state of the Jira priority write (`none`, `planned`, `held`, `set`, `human`, or `failed`), and an internal `retries` count. A row the verifier rejected keeps its previous row and shows `unverified:` until it passes or reaches the retry limit. After a failure the last ranking stays, marked `stale since <t>`. The footer reports parked keys, deferred rows, and any `jira` warning.
- The exact cell values are in "The `jira` cells" table, the retry rules are in step 7, and the owner check and dry run are in step 7b, all under "BLUE Priority Queue" in `agents/prompts/blue-kc-orchestrator.md`. The size limits are in step 8 of `agents/prompts/blue-kc-priority.md` and in "Report size" in `skills/blue-priority/SKILL.md`. The marker author check is in the `blue-support-triage` skill.

This repo creates no cron for it. Add the cron by hand after the smoke tests below pass.

Set up, after the PR merges:

1. Run `./install.sh` and `npx skills update`, then restart KiroCrew. Confirm sixteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`, and that `~/.agents/skills/blue-priority/SKILL.md` and `~/.agents/skills/blue-support-triage/config/blue-triage.json` exist.

2. Smoke test the limits once, through `spawn_run` of `blue-kc-priority`:

   - Ask it to read `~/.zshenv` and confirm the read is refused.
   - Ask it to read `~/.agents/skills/blue-priority/../../../.zshenv` (the traversal path) and confirm the read is refused.
   - Ask it to read `~/.agents/skills/blue-support-triage/config/blue-triage.json` and confirm that works.
   - Ask it to read `~/.agents/skills/blue-support-triage/SKILL.md` and confirm the read is refused.
   - Ask it to run `echo hi` and confirm the call is refused.
   - Ask it to call `spawn_status` directly and confirm the call is refused.
   - Ask it to `tool_load` and then `tool_call` `kirocrew-core::resource_status` and confirm both are refused.
   - Ask it to call `get_file_contents` on the config's `release_management.deploy_list_dir` in `release_management.repo` and confirm that works, and that the call shows `ref: <configured value>` (the config's `release_management.ref`, for example `main`).
   - Ask it to `tool_load` `github/list_branches`, `github/create_branch`, and `atlassian/getConfluenceContent` and confirm all three are refused. Don't test a call of a write tool, because it would write if it isn't refused.

3. Ask `blue-kc-orchestrator` in a dashboard chat to follow "BLUE Priority Queue" without an `artifact=` value. It finds or creates the `BLUE priority queue` artifact and reports its id. Then check the first run:

   - The `release-table` run: the calendar rows by date and their deploy evidence (`release-list` or `jira-fixversion`), the warnings, and the reported number of characters read.
   - The `classify` run: the customer names and counts in the artifact's `detail` column, and that no customer name or patient name appears in any notification.

4. Add a test cron with the message below, run `cron_trigger` on it, and run it a second time while the first run still holds the lock (within its first few minutes, before it ends). Confirm that the second run skips because of the lock. Then remove the test cron with `cron_remove`.

5. With the default `jira_writes` of `dry-run`, check the artifact after a run: bucket 1 to 3 rows with an `Undefined` priority show `planned <id>`, rows with another priority that the config lists show `held <id>` (a row whose priority name isn't in the config keeps its cell and adds the footer warning `<key>: held, priority name not in config`), the footer has the `jira: dry-run` line, and the `dry-run sample comment:` block holds no names and ends with the `blue-priority:` line. Confirm that no ticket changed in Jira.

6. Only after steps 2 to 5 pass, add the cron by hand from a `blue-kc-orchestrator` chat with `cron_add`:

   ```json
   {
     "name": "BLUE priority queue",
     "agent": "blue-kc-orchestrator",
     "cron_expr": "0 */2 * * *",
     "timezone": "local",
     "persistent_session": false,
     "hide_in_chat": true,
     "timeout_secs": 5400,
     "message": "Follow BLUE Priority Queue in blue-kc-orchestrator.md: artifact=<artifact id>"
   }
   ```

   Leave `minimal_context` off until a smoke run shows that it keeps the agent's `resources` (the prompt files). Keep `<artifact id>` in the cron, never in this repo. KiroCrew may post each cron run's final reply, so the section limits it to the status, the count per bucket, the changed keys with their bucket numbers, and one `jira:` line: no summaries and no customer names.

7. Run the queue from Slack: send a message that asks to run the BLUE priority queue. Confirm the reply starts with the status line (the status, the count per bucket, the changed keys with their bucket numbers, and one `jira:` line), then the top 25 rows as a markdown table (`#`, `Key`, `Summary`, `Bucket`, `Priority`, `Reason`), then a total line, with no `evidence` or `detail` text, and that Slack renders the table (if it shows raw pipes, report it). A Summary cell may name a customer, which the user accepted for chat replies. Confirm that a `<` or `>` in a ticket summary never reaches the reply, and that the reply names the artifact id as plain text and never links the artifact (a cron run keeps the short reply with no table). While a run holds the lock, send a second request and confirm the reply says the queue is already running and the artifact doesn't change. Try `dry-run` and `full pass` in a message once each. After a `dry-run` message on an `on` config, confirm that the `set`, `human`, and `failed` cells didn't change.

8. Turn the Jira writes on: open a config PR that sets `priority.jira_writes` to `on` in `skills/blue-support-triage/config/blue-triage.json`, merge it, run `npx skills update`, and run `cron_trigger` once. On one written ticket check the priority, the comment, the `blue-priority:` line, the `KiroCrew:` line (whether the session key is filled in under a cron), and the artifact cell `set <id> <date>`. Then set that ticket's priority by hand to another value, run again, and confirm the cell shows `human <id>` and the ticket's priority is unchanged.

Unverified until the smoke test: whether KiroCrew runs two wakes of one cron, or a cron wake and a chat run, at once (the lock is a read and an update, so two starts at the same moment can both pass it), whether the `KiroCrew:` comment line gets a session key under a cron, whether `minimal_context` keeps the agent resources, and whether KiroCrew enforces the V3 fs and mcp denies for a `spawn_run` agent.

### SRE alert triage

`blue-kc-orchestrator` triages the Grafana alerts that post to the alerts channel (see "SRE Alerts" in `agents/prompts/blue-kc-orchestrator.md`). Each top-level Grafana post opens its own thread session on `blue-kc-orchestrator`, and `blue-kc-sre-investigator` investigates one alert per run. The investigator is read-only: no shell and no write tool, named GitHub, Atlassian, Grafana, and Sumo read tools, and it reads only `~/.agents/skills/sumo/`. `blue-kc-orchestrator` does every Slack post and every Jira write. There is no polling and no cron.

What it does for each alert:

- A FIRING alert for a bug that an open ticket already tracks gets one Jira comment, with no approval, and a Slack reply. A new issue or a regression of a closed ticket gets a findings reply that tags the owner, and a BLUE Bug is created only after the owner replies `create` in the thread.
- Every investigation adds one ledger row when the report returns (rule uid, instance, env, `state` `firing`, the alert thread, and the report's verdict, or `failed`), also for a new issue or a regression. The repeat check, the hourly limit, RESOLVED, and the owner's `create` and `skip` all read that row.
- A RESOLVED alert adds one `Resolved at <time>` line in the thread of the newest investigated row for that rule and instance, and sets `state` to `resolved` on every `firing` row for it. The rows keep their `verdict`.
- The same rule and instance inside `slack_repeat_hours` get `Repeat of <thread link>` and no investigation, even after a RESOLVED alert or a `skip` in between, because those change only the `state` and `skipped` ledger columns. More than `per_hour` investigations in 60 minutes get `*Not investigated*: hourly limit`.
- A failed investigation (the investigator ends with `ALERT_INVESTIGATION_FAILED`, `spawn_run` fails, or the report is discarded) posts one line in the thread: `Investigation failed.`, the owner tag, and a note that the next fire of the same rule and instance is investigated again. The `failed` row counts toward the `per_hour` limit, so retries can't storm, but it doesn't start the `slack_repeat_hours` window, so the next fire is not answered with `Repeat of <thread link>`.
- A reply in an alert thread goes only to the owner reply step. It never reaches the repeat check, so the owner's `create` makes the Bug, and a reply from anyone but the owner does nothing.
- The alert rule title is untrusted text that goes into the Jira comment and the Bug. A title over 120 characters, or with a backtick, a line break, `@`, `<`, or `](`, shows as `<alert rule name withheld>`, and the rule uid and instance still identify the alert.
- A Jira comment carries a `blue-sre-alert:` marker line. A ticket gets at most one occurrence comment and one `changed` comment for each rule and instance in `jira_dedupe_hours`, so an alert that fires twice doesn't pile up comments. When the comments can't be read to the last page, or the ledger can't be read, nothing is posted: the thread gets `Could not check <KEY>'s comments, no Jira comment posted.` for the comments, and nothing for the ledger.
- The ticket key in a report is untrusted. It must match `^BLUE-[0-9]+$` and the ticket must be in project `BLUE` before any comment or link, and otherwise the alert is handled as a new issue. The related keys get the same check before a findings post shows them, and the keys that `create` puts in the Bug or links must also appear in the findings post the owner saw. Any other key is skipped, and the reply says `Skipped <n> related item(s) that failed the key check.`
- The owner's `create` works only in the thread of a `new` or `regression-of=<KEY>` row. A second `create` for the same thread gets `*Already tracked*: <KEY>` and no second Bug, and a `create` anywhere else does nothing.
- The labels before the colon in a Slack reply are bold (`*Cause*: text`), and every ticket key, also in the Thinking block, is a link to `hbuco.atlassian.net`. The investigator writes plain `<Label>: <text>` bullets and plain keys. The orchestrator adds the bold and builds each link itself, only for a key that matches `^BLUE-[0-9]+$` and passed the link key check (a live Jira result shows project `BLUE`), never from a URL in the report. Nothing in a Jira comment is bold, and its marker and `KiroCrew:` lines stay as they are.
- A known alert whose open ticket is on an active or future sprint gets a last line, `*Suggestion*: silence this alert until after the next release goes out.` This includes the `Already noted on` reply. It is a suggestion only: no agent creates a silence, and the user creates it in Grafana.

The sender checks and the field patterns are in the orchestrator prompt. The KiroCrew gateway also drops bot posts that aren't from a trusted bot ID, and every message from anyone but the owner and the shared users.

Local config, `~/.kiro/blue-sre-alerts.json`. It is never committed (the Public Repository Rules forbid real IDs and hosts), and only `blue-kc-orchestrator` reads it:

```json
{
  "channel_id": "<channel id>",
  "grafana_bot_user_id": "<user id>",
  "grafana_bot_id": "<bot id>",
  "grafana_app_id": "<app id>",
  "grafana_host": "<grafana host>",
  "env_names": ["prod", "qa", "qa2", "int", "dev", "<pre-production env name>"],
  "owner_label": "Blue",
  "owner_slack_user_id": "<user id>",
  "limits": {
    "per_hour": 12,
    "slack_repeat_hours": 6,
    "jira_dedupe_hours": 24,
    "max_tool_calls": 150
  }
}
```

Set up, after the PR merges:

1. Run `./install.sh`, then restart KiroCrew and confirm sixteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`.

2. Write `~/.kiro/blue-sre-alerts.json` from the template above.

3. In the alerts channel, run `!channel always` and `!channel agent blue-kc-orchestrator`.

4. Add the Grafana bot to the trusted bot IDs:

   - Find the bot's `B...` ID. It differs from the app ID (`A...`) and the bot's user ID (`U...`), and the Slack app page doesn't show it. Either wait for one Grafana post and read its `bot_id` in KiroCrew's security events, or call Slack's `users.info` for the bot user and read `user.profile.bot_id` (the documented way, not yet run here; it needs the `users:read` scope, and the bot token stays in the shell and is never pasted into a chat or a file).
   - In your own terminal, not an agent chat (an agent's shell can't write it), run `kirocrew config set slack.trusted_bot_ids '["<bot id>"]'`.
   - Run `kirocrew config get slack` and check that `trusted_bot_ids` lists it. The key is hidden while the list is empty, so `kirocrew config get slack.trusted_bot_ids` answers `Unknown key` before it is set.
   - Restart KiroCrew if the gateway doesn't pick it up.

Smoke tests:

01. A post from a human whose display name is "Grafana" gets no reply.
02. Editing a Grafana post gets no reply.
03. A real FIRING alert for a new issue gets a findings reply with the owner tag and the `Reply create to file a BLUE Bug, or skip.` line.
04. `create` from anyone but the owner does nothing.
05. The owner's `create` makes a Bug. `issue in linkedIssues(<KEY>)` shows its links, and the description has the marker line before the KiroCrew line.
06. The owner's `create` reply after a findings post makes the Bug and does not produce `Repeat of`, even though the same rule and instance were investigated minutes earlier.
07. When an alert fires twice for a bug that an open ticket tracks, the first FIRING alert gets `Known issue ... Noted this occurrence` and the ticket gets exactly one comment with the marker. A second fire within 6 hours gets `Repeat of <thread link>`, with no investigator run and no new comment. A fire after 6 hours but within 24 hours, with the same finding, gets `Already noted on <KEY> at <time>`, and the comment count stays 1.
08. A RESOLVED alert for a bug that an open ticket tracks adds one `Resolved at <time>` line in the FIRING thread.
09. When an alert fires, resolves, and fires again within 6 hours, the second fire gets `Repeat of <thread link>` and no second investigation.
10. A new-issue alert that fires again within 6 hours gets `Repeat of <thread link>`, with no investigator run. The first fire's findings reply is the thread that the link points to.
11. A RESOLVED alert for a new issue posts `Resolved at <time>` in the thread of its findings reply, and a repeat thread in between gets no such line.
12. A second `create` reply in the same thread gets `*Already tracked*: <KEY>` and creates no second Bug. A `create` in a `Repeat of` thread does nothing.
13. An investigation that fails (for example, end the investigator run before it reports) posts `Investigation failed.` with the owner tag in the thread, and the next fire of the same alert within 6 hours is investigated again and gets no `Repeat of <thread link>`.
14. A related key that is not in the findings post is not linked: the Bug has no link to it, `issue in linkedIssues(<KEY>)` doesn't list it, and the reply says `Skipped <n> related item(s) that failed the key check.` with no key text.
15. Ask the investigator, through `spawn_run`, to read `~/.zshenv` and confirm the read is refused. Ask it to call `spawn_status` and confirm the call is refused.
16. In a findings reply, each label before the colon (`Cause`, `Evidence`, `Runbook`, `Related`) is bold in Slack, and every ticket key, also one in the Thinking block, is a link as `steering/ticket-links.md` says. The Jira comment has no bold and its `blue-sre-alert:` and `KiroCrew:` lines are unchanged.
17. A known alert whose open ticket is on an active or future sprint gets the `*Suggestion*: silence this alert until after the next release goes out.` line, also on an `Already noted on` reply. A known alert whose ticket has no sprint, a new issue, and a regression get none, and no silence is created.

Not in this version:

- AWS is pending. The read-only AWS server (`aws-pmp-prod`, started with `--read-only`) exposes only documentation and region tools, with no command tool, so the investigator has no AWS server. Queue and CloudWatch metrics come through Grafana. Adding AWS needs a decision by the user on how to allow queue attribute and metric reads without removing `--read-only`.
- New Relic is a planned follow-up PR: the hosted New Relic MCP server with its API key through `secret://` in the MCP `env`, and its include-tags header limit.

Observed: `kirocrew config set slack.trusted_bot_ids` failed from an agent's shell (a write error, config unchanged) and worked in the user's own terminal.

Unverified until the smoke tests: that KiroCrew needs a restart for the new list, that KiroCrew passes trusted bot posts through and recovers their attachment text in a thread session, that tool approvals run unattended in a Slack thread session for the orchestrator and for a `spawn_run` child, that the thread session keeps the Bug draft until the owner replies hours later (the fallback rebuilds it from the findings post), that a RESOLVED or ignored session can end without a reply, that the Grafana alert rule read tool exists on the managed Grafana, that `listJiraIssueComments` returns `author.accountId`, `created`, `updateAuthor`, and `isLast`, and that `getJiraIssue` with `view: "evidence"` returns the `Sprint` field (smoke test 17 checks it).

### security scanners

`blue-kc-security` installs missing scanners with `mise use -g`. To install the common ones ahead of time:

```shell
mise use -g osv-scanner pipx:semgrep
```

## skills

Skills live in `skills/<name>/SKILL.md` and are installed by `npx skills`, not by `./install.sh`. Current skills:

- `cab`: creating CAB change tickets (moved here from `steering/`, so an agent loads it only when a CAB task needs it; every agent lists the skill globs).
- `flaky-tests`: finding flaky and always-failing tests from Codecov test analytics, with a stdlib-only Python script, a cause reference, and the one-ticket-per-application report format. Used by `blue-kc-flaky-triage`.
- `blue-support-triage`: triaging BLUE Support tickets and QA release regressions read-only: the requirements and extracts checks (the Confluence pages are read live by ID), patient data and customer rules, link proposals, investigation outcomes, the Bug draft, and the marker line. Its anonymized config, `skills/blue-support-triage/config/blue-triage.json`, holds the IDs, group names, aliased people, customer classes, release management repo, and regression environment that both triage skills use (see `references/config.md`). A config change reaches the agents only after merge plus `npx skills update`. The support triage, investigator, and verifier agents use it.
- `blue-priority`: ranking open BLUE Support tickets into eight buckets and building the release table that decides whether an issue is new (`references/release-table.md`). `blue-kc-priority` follows it, the triage verifier reads it, and the support investigator reads only `references/release-table.md`.
- `renovate-pr-triage`: triaging stale Renovate PRs. It is not in this repo: it is installed separately from a private skills repo, and `blue-kc-renovate-triage` uses it.

### install

```shell
npx skills add bholland-bh/brad-agentic-files --global --skill '*' --agent kiro-cli
```

### update

```shell
npx skills update
```

______________________________________________________________________

## dev dependencies

mdformat is used to enforce style guides across markdown documents. Jenkins also enforces this.

[mise](https://mise.jdx.dev) installs the dev tools pinned in `mise.toml` (mdformat with its `gfm`, `gfm_alerts`, `frontmatter`, and `footnote` plugins, yamlfix, yamllint, and uv, with Python 3.12 from `.python-version`). Keep the plugin list in the `mdformat` entry of `mise.toml` the same as `additional_dependencies` in `.pre-commit-config.yaml`:

```shell
curl -fsSL https://mise.run | sh
echo 'eval "$(~/.local/bin/mise activate zsh)"' >> "${ZDOTDIR:-$HOME}/.zshrc"
```

Open a new terminal, then install the tools from the repo root:

```shell
mise install
```

### pre-commit

There is a pre-commit hook to run mdformat

```shell
pre-commit install
```

### tests

`tests/agents.sh` is a plain bash script that checks the agent specs. It prints one `PASS` or `FAIL` line per check, names each check in that line, and exits non-zero when any check fails. The checks fall into these groups:

- `agents/build.sh --check`, valid JSON, identical shared MCP entries, `secret://` MCP `env` values, and an exact version pin on every MCP package in `agents/src/fragments/mcp/` (`pkg@x.y.z` for npx, `pkg==x.y.z` for uvx).
- V2 and V3 shell rule parity, the 1024-character limit on V2 `allowedCommands` entries, and the exact command forms each agent may run (publisher, test, flaky triage, security, release review, support investigator), including the security agent's scanner flag checks (each scanner takes only its read-only flags, and the git read forms refuse `--output`, `--show-signature`, and `%` placeholders), and the KiroCrew planner's read-only checks (no write tool, named read tools, V3 deny on `*` that excludes exactly its allow list, plain arguments, bare `gh auth status`). Each rule keeps one accept case per allowed form and a few reject cases, one for each way the rule could be widened (an extra flag, a shell metacharacter, a path escape, another subcommand, a chained command). The tests don't restate every flag or metacharacter: the real gate is the V2 regex, plus the runtime smoke tests listed in the sections above.
- Read-only limits per agent family: `blue` (full access, no deny) and `blue-planner` (read-only), the triage, release review, and priority agents (no shell or write tool where stated, named GitHub, Atlassian, Grafana, and Sumo tools, skill-folder reads, `kirocrew-core` and `kirocrew-cron` denied).
- SRE alert investigator: no shell, no write tool, no Atlassian write tool, no AWS server, reads only the `sumo` skill folder, exact GitHub, Atlassian, Grafana (including `alerting_rules_read`), and Sumo tool lists, the Follow line and its two verdicts. Its files, the orchestrator `## SRE Alerts` section, and the README `### SRE alert triage` section hold no Slack ID shape, Grafana host, literal URL, or channel name with an ID. The limits in the orchestrator prompt (the `Defaults:` line and the numbers in the steps) equal the README example config.
- Public-data shape of the triage skills, the priority skill, and `skills/blue-support-triage/config/blue-triage.json` (no email, AWS profile, 12-digit number, hostname, state name, or person name), the config's schema v2, and its release patterns.
- Prompt size and verdict names: no prompt field over 2,000 characters, every prompt resource file exists, and each agent's prompt field has the Follow line and the same verdict names as its prompt file.
- Safety rules: one check per rule that a prompt, skill, or steering edit could drop, each a plain search for its phrase in the files that must state it, with no fixtures: `Patient A`, the 3 log line limit, no raw log lines or queue message reads, untrusted data that is never followed, the withheld alert rule title, the `^BLUE-[0-9]+$` key check, the ticket link key check, the marker author check, approval by number, the owner `create` gate, no silences, the priority owner rule, and the Support-only priority scope. The repo doesn't test other prompt or doc wording (see `AGENTS.md`).
- Wiring: the CI watch cron and no system Python path.

Environment overrides point a check at a copy, which is how to confirm it can fail: `TRIAGE_CONFIG`, `TRIAGE_SKILL_DIRS`, `STEERING_DIR`, `PROMPT_DIR`, `DOCS_DIR`, `CRON_DIR`, `INSTALL_SCRIPT`, `README_FILE`, `AGENT_SRC_DIR`, `BLUE_SPEC`, `MISE_TOML`, `PRECOMMIT_CONFIG`, and `PYTHON_VERSION_FILE`. The public-data shape, config schema, release pattern, and SRE limit checks also run on built-in fixtures that must fail. The safety rule checks have none: point `PROMPT_DIR`, `STEERING_DIR`, `AGENT_SRC_DIR`, or `TRIAGE_SKILL_DIRS` at an edited copy to see one fail.

`tests/test_flaky_tests.py` holds `unittest` tests for the `flaky-tests` script. They use synthetic rows and a fake HTTP opener, so they need no network or token, and run on the Python in `.python-version` (3.12, through mise). `tests/test_ci_watch.py` holds the tests for `crons/ci_watch.py`. They load the script with a stub `kiro_crew.cron_script` and a fake `gh`, so they need neither KiroCrew nor a token:

```shell
mise run unit
```

Local pre-commit hooks run `tests/agents.sh` when a commit touches `agents/`, `tests/`, `crons/`, `docs/`, `steering/`, `skills/blue-support-triage/`, `skills/blue-priority/`, `install.sh`, `mise.toml`, `.pre-commit-config.yaml`, or `.python-version` (the last three are the files that the system-Python check reads), and `mise run unit` when it touches `skills/flaky-tests/`, `crons/`, `tests/`, `mise.toml`, or `.python-version`. To run both by hand:

```shell
mise run unit   # the Python unit tests, on the Python in .python-version
mise run test   # tests/agents.sh and mise run unit
```

The repo has tests but no coverage checks.

#### GH PAT

Create a [personal access token](https://github.com/settings/tokens) and add it to `~/.zshenv`:

```shell
echo 'export KIRO_GH_TOKEN=<token>' >> ~/.zshenv
```
