# brad-agentic-files

Agentic configuration for the user

## agent setup

### steering install

```shell
./install.sh
```

This copies every `steering/*.md` file into `~/.kiro/steering` (plus every `agents/*.json` file into `~/.kiro/agents` and every `agents/prompts/*.md` file into `~/.kiro/prompts`, see [agents](#agents)). The steering files are `blue-jira.md`, `coderabbit.md`, `git.md`, `public-repo.md`, and `tests.md`. Re-run it after every change in this repo, because the targets are copies and don't follow edits. It also removes copies of files that no longer exist here, and replaces links left by earlier versions of the script. An existing file in `~/.kiro/steering` that differs from the repo copy is backed up to `<name>.bak` before it is replaced.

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
- `agents/src/fragments/` holds the blocks that several agents share byte for byte: one file per shared MCP server entry in `mcp/`, the common `resources` globs in `resources.json`, the read-only git `allowedCommands` in `shell-git-read.json`, and the secret-holding V2 `deniedPaths` of the triage and release review agents in `secret-paths.json`.
- In a source, `{"$include": "<fragment>"}` is replaced by `agents/src/fragments/<fragment>.json`, and `{"$splice": "<fragment>"}` inside an array is replaced by the elements of that fragment's array.

The build fails on an unknown fragment, and on any `agents/*.json` file that has no source in `agents/src/`. `install.sh` copies only `agents/*.json`, not subdirectories, so nothing in `agents/src/` is installed. The build needs bash and jq 1.6 or later (tested with jq 1.8.1, `brew install jq`).

| Agent | Model | Role |
| -- | -- | -- |
| `blue` | `claude-opus-5.5` | Plain Kiro CLI agent, not a KiroCrew agent. Full access by the user's decision: all tools and commands, read and write under `~/**`, and no deny rule in V2 or V3. Works directly with the user and never delegates. Same MCP servers as `blue-kc-orchestrator` |
| `blue-planner` | `claude-opus-5.5` | Plain Kiro CLI planner that talks to the user directly. Read-only for files, shell, GitHub, and Atlassian in V2 and V3 (no write tool or `code` tool, `fs_write` denied, shell limited to a read-only list with output redirection, command substitution, a lone `&`, newlines, and `(` (zsh process substitution and glob qualifiers) denied, and quotes, backslashes, `$`, and `{` denied in `git diff`, `git log`, and `git show` so `--output` can't be hidden, named read-only GitHub and Atlassian tools). The other MCP servers are allowed whole, so only the prompt limits them (see [docs/agent-design.md](docs/agent-design.md#blue-and-blue-planner)). Hands an approved plan to `blue` |
| `blue-kc-orchestrator` | `claude-sonnet-5.5` | Main KiroCrew agent and the only one that delegates. Does ops and research work, and runs the pipeline with `spawn_run` |
| `blue-kc-planner` | `claude-opus-5.5` | Investigates, asks clarifying questions, and returns an implementation plan to `blue-kc-orchestrator`. No write tool, read-only shell, never spawns agents |
| `blue-kc-dev` | `claude-sonnet-5.5` | Implementer: finds the repo's linters, formatters, static checks, and pre-commit config itself, runs the ones the repo's CI runs before it commits, then commits. Never pushes or opens PRs (workflow in `agents/prompts/blue-kc-dev.md`). Only the atlassian, aws-knowledge, github, and opentofu MCP servers |
| `blue-kc-reviewer` | `claude-opus-5.5` | Read-only check of the branch diff against the original task and plan, for anything missed or problematic |
| `blue-kc-security` | `claude-opus-5.5` | Read-only security review of the diff, with scanners. Runs only when the diff touches application or infrastructure files |
| `blue-kc-test` | `claude-haiku-5.5` | Runs the repo's tests and coverage checks, and compiles test assets, without editing files, only when the repo has tests (see the [test gate](agents/prompts/blue-kc-pipeline.md)) |
| `blue-kc-publisher` | `claude-sonnet-5.5` | The only agent that publishes the branch and opens the PR, then does the Jira post-PR steps (it skips the comment when `blue-kc-orchestrator` batches several PRs for one ticket into one comment). No file-write tool, shell limited to read-only git, publishing `BLUE-` branches, two rebase commands, `gh pr view`, `gh pr list`, `gh auth status`, and the exact `gh pr create` and `gh pr edit` forms that read a `/tmp/pr-*.md` body file. Rebase and update rules: `agents/prompts/blue-kc-publisher.md` and [docs/agent-design.md](docs/agent-design.md#blue-kc-publisher). Only the atlassian and github MCP servers |
| `blue-kc-ci-reviewer` | `claude-haiku-5.5` | Reads GitHub checks, Jenkins builds, and Codecov coverage for the PR |
| `blue-kc-flaky-triage` | `claude-sonnet-5.5` | Weekly read-only flaky test triage with the `flaky-tests` skill. Its only shell command is the skill script. It drafts one ticket per application and never creates tickets, branches, or PRs. Only the atlassian (read tools), github (read tools), and jenkins MCP servers |
| `blue-kc-renovate-triage` | `claude-sonnet-5.5` | Read-only triage of stale Renovate PRs with the `renovate-pr-triage` skill. No shell and no write tool. It drafts one ticket per root cause and never creates tickets, edits `renovate.json`, or comments on or closes PRs. Only the atlassian (read tools), github (read tools), and jenkins MCP servers |
| `blue-kc-support-triage` | `claude-sonnet-5.5` | Read-only BLUE Support triage with the `blue-support-triage` skill: finds the untriaged Support tickets, QA regressions, and developer customer Bugs, checks the requirements against the live pages, proposes links, and drafts comments. No shell and no write tool. Reads only its skill folder. Only the atlassian (read tools) MCP server |
| `blue-kc-support-investigator` | `claude-opus-5.5` | Read-only investigation of one triage ticket per run: code at a commit SHA, logs, the regression environment, the `new=` and customers values, and the comment and Bug drafts. Its shell runs only `kubectl --context <ctx> -n <ns> get` for seven kinds. Reads only the `blue-support-triage` and `sumo` skill folders and the release table reference of `blue-priority`. Only the atlassian, github, grafana, and sumo-mcp-readonly MCP servers, each with named read tools |
| `blue-kc-triage-verifier` | `claude-opus-5.5` | Read-only check of every triage and investigation draft against the live Confluence pages, the config, the skills, Jira, and GitHub history before any Jira write. No shell and no write tool. Reads only the `blue-support-triage` and `blue-priority` skill folders. In `priority` mode it checks the changed priority classifications and the release table. Only the atlassian (read tools) and github (four read tools) MCP servers |
| `blue-kc-priority` | `claude-sonnet-5.5` | Read-only BLUE priority queue with the `blue-priority` skill: ranks the open BLUE Support tickets into eight buckets (`classify`), or builds the release table (`release-table`), and returns it to `blue-kc-orchestrator`, which stores it in the priority queue artifact. No shell and no write tool. Reads only the `blue-priority` skill folder and the config folder of `blue-support-triage`. Only the atlassian (six read tools, no page body reads) and github (`get_file_contents` only, for the deploy list folder) MCP servers |
| `blue-kc-release-review` | `claude-opus-5.5` | Read-only pre- and post-release review research with the private `pre-release-review` and `post-release-review` workspace skills. Its shell runs only fixed read-only `git`, `kubectl get`, `aws` describe, get, and list, and `gh api` GET forms. It reads only the steering, its prompt, the installed skills, the workspace skills, clones, and `AGENTS.md`, and `/tmp/BLUE-*/`, with credentials, `.env`, `.envrc`, key, SQL dump, Terraform state, history, and git config files denied inside them. It writes only its drafts, manifest, and inventory under `/tmp/BLUE-*/`, never into the git worktrees and clones there. It proposes every action and never posts, creates tickets, or runs a `kubectl exec`. Only the atlassian (read tools), github (read tools), grafana (read tools), jenkins, and sumo-mcp-readonly MCP servers |

### runtimes

| Runtime | Entrypoint and orchestrator | Planner | Implementer | Stage agents |
| -- | -- | -- | -- | -- |
| KiroCrew | `blue-kc-orchestrator` | `blue-kc-planner` | `blue-kc-dev` | `blue-kc-reviewer`, `blue-kc-security`, `blue-kc-test`, `blue-kc-publisher`, `blue-kc-ci-reviewer` |
| KiroCrew, scheduled | `blue-kc-orchestrator` (cron) |  |  | `blue-kc-flaky-triage`, `blue-kc-release-review`, `blue-kc-priority` and `blue-kc-triage-verifier` (priority queue) |
| KiroCrew, on request | `blue-kc-orchestrator` |  |  | `blue-kc-renovate-triage`, `blue-kc-support-triage`, `blue-kc-support-investigator`, `blue-kc-triage-verifier` |
| Kiro CLI | `blue` | `blue-planner` | `blue` | none |

The `blue-kc*` agents are for KiroCrew only. `blue` and `blue-planner` are plain Kiro CLI agents: they have no `crew` block, don't use `spawn_run`, and don't return `QUESTIONS` or `PLAN_READY` verdict lines. `install.sh` installs them with the others, because it copies every `agents/*.json` file, so it needs no change. To make `blue` the default agent in Kiro CLI:

```shell
kiro-cli settings --global chat.defaultAgent blue
```

After `./install.sh`, restart KiroCrew and confirm all fifteen `blue-kc*` agents appear in `~/.kiro/crew/mcp-gateway/agents/`. Rerunning `./install.sh` also removes copies in `~/.kiro/agents` of files deleted or renamed in this repo.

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

The `atlassian`, `github`, and `aws-knowledge` MCP entries must be identical in every agent that lists them, or KiroCrew refuses to run the agent as a helper (and a differing `atlassian` entry asks for a second sign-in). Each entry lives once in `agents/src/fragments/mcp/`, and `tests/agents.sh` checks that it has one value. After changing an entry, run `agents/build.sh` and `./install.sh`, start a new chat, and sign in once. The reasons, the `github` header, the read-only agents' tool lists, and the publisher's rules are in [docs/agent-design.md](docs/agent-design.md#identical-atlassian-github-and-aws-knowledge-entries).

### pipeline

`blue-kc-orchestrator` runs every stage with `spawn_run`, because KiroCrew refuses in-chat handoff to agents that define their own MCP servers or shell limits. No other agent spawns anything:

```text
blue-kc-planner (questions, plan) -> blue-kc-orchestrator (relay to user, get approval) -> blue-kc-dev (implement, commit)
  -> blue-kc-reviewer + blue-kc-security -> blue-kc-test -> blue-kc-publisher (publish, PR) -> blue-kc-ci-reviewer
```

`blue-kc-security` runs only when the diff touches application or infrastructure files, and `blue-kc-test` only when the repo has tests. `blue-kc-dev` owns pre-commit, linters, and formatters. The gates, verdicts, fix loops, and what each stage prompt must include are in [agents/prompts/blue-kc-pipeline.md](agents/prompts/blue-kc-pipeline.md), which only `blue-kc-orchestrator` loads. The flow charts are in [docs/agent-flow.md](docs/agent-flow.md).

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

1. Run `./install.sh`, then restart KiroCrew and confirm fifteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`.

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

1. Run `./install.sh`, then restart KiroCrew and confirm fifteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`.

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

1. Run `./install.sh` and `npx skills update`, then restart KiroCrew. Confirm fifteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`, and that `~/.agents/skills/blue-support-triage/SKILL.md`, `~/.agents/skills/blue-priority/references/release-table.md`, and `~/.agents/skills/sumo/SKILL.md` exist.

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
- The ranking has `rank`, `key`, `summary`, `bucket`, `basis`, `priority`, `created` (a date), `updated`, `reason` (at most 120 characters), `evidence`, `detail`, and an internal `retries` count. Customer names and their cited spans are only in `detail`. A summary whose ticket text held an instruction aimed at an agent shows `[withheld: embedded instruction]`.
- A row the verifier rejected keeps its whole previous row and its previous `updated` time, so the next run tries it again, and its reason starts with `unverified:`. A rejected new row goes to bucket 8. After 3 rejections or failed reads in a row it shows `unverified (retry limit):` and isn't tried again on incremental runs until the ticket changes; the daily full pass may try it once a day. The footer lists the parked keys. A bucket 1 row whose priority class or customer count the verifier couldn't confirm (`drop`) moves to bucket 2 with the reason `customer class unconfirmed`. An `unverified` row never sends a notification.
- The `jira` column (before `retries`) is the state of the Jira priority write for the row: `none` (nothing planned or written), `planned <id>` (dry run: would write that priority ID), `held <id>` (dry run: the row's `priority` cell is a name that the config maps to `<id>` and that is not Undefined, so `on` mode would need the owner check; in `on` mode a row whose value the queue owns is written; a name the config doesn't map keeps the row's previous cell and adds the footer warning `<key>: held, priority name not in config`), `set <id> <date>` (written and confirmed), `set <id> <date> was <prev> comment <n>` (the edit landed and the comment is owed: it failed `<n>` times and is retried, or `<n>` is 1 because the confirm read call failed after the edit; `<prev>` is the priority ID before the write; the row is retried whatever its `priority` cell holds, and the retry checks only that the live priority ID still equals `<id>`, never `updated`), `set <id> <date> was <prev> comment failed` (the comment failed 3 times), `human <id>` (a person's value, never overwritten), and `failed <n> <id>` (the write failed `<n>` times, and the count stops at 3: a `failed 3` row that is retried and fails again stores `failed <min(n+1, 3)> <id>`, so it stays `failed 3` and is parked again). When a comment retry finds that the row's bucket changed while the live priority is still the written one, it posts a short late comment (`bucket=none` in its `blue-priority:` line) instead of dropping the comment, and the cell becomes `set <id> <date>` (it was `set <id> <date> was <prev> comment <n>`). When `atlassianUserInfo` fails or returns no account id, the marker path of the owner check is unavailable for the run: rows with an Undefined priority, a `set <live id>` cell, and comment retries run as usual, every other row is skipped with the warning `<key>: owner check unavailable` and counts as a failed Jira call, and the footer says `jira owner lookup failed`. Posting a comment moves the ticket's `updated`, so each written ticket is reclassified once more by the next incremental run (accepted). A read that fails before an edit skips the key, keeps its cell, and counts as a failed Jira call. A dry run adds a `jira: dry-run` footer line and one `dry-run sample comment:` block, and it never rewrites a `set`, `human`, or `failed` cell, also when a chat `dry-run` word forces it on an `on` config.
- A row is `changed` only when its bucket or its `basis` changed, so a full pass doesn't send every row to the verifier. The agent sends the list of keys in scope, full rows only for new and changed items, and short rows only for unchanged items whose priority, dates, or bucket moved. It sends at most 15 full rows per run, fewer under the 20,000-character cap, so a queue larger than that takes more than one run. Retried rows go last, at most 5. The footer counts the deferred rows, which later runs report.
- A triage marker counts only when the account the agents post with or a team member wrote it, and, when Jira returns an editor for the comment, edited it (the marker author check). Without the editor field, an edit by someone else with the Edit All Comments permission is an unverified residual risk.
- The verifier checks the agent's key list against its own scope query. When the list doesn't match, or verification fails, nothing is removed from the ranking, and the footer says `key list not verified: nothing removed`. The Jira priority writes are skipped too (footer `jira writes skipped: key list not verified`, or `jira writes skipped: verification failed` after `VERIFY_FAILED`).
- A release that goes to PROD shifts the windows only at the next table rebuild (the first run after 06:00, or a table older than 24 hours).
- When a run sees a new deploy list file for a version on the fallback, the header shows `deploy lists pending:` and the next run rebuilds the table, so that update is one run late.
- After a failure, the last ranking stays, marked `stale since <t>`, and one notification goes out per failure streak.

This repo creates no cron for it. Add the cron by hand after the smoke tests below pass.

Set up, after the PR merges:

1. Run `./install.sh` and `npx skills update`, then restart KiroCrew. Confirm fifteen `blue-kc*` specs appear in `~/.kiro/crew/mcp-gateway/agents/`, and that `~/.agents/skills/blue-priority/SKILL.md` and `~/.agents/skills/blue-support-triage/config/blue-triage.json` exist.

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

   Leave `minimal_context` off until a smoke run shows that it keeps the agent's `resources` (the prompt files). Keep `<artifact id>` in the cron, never in this repo. KiroCrew may post each run's final reply, so the section limits it to the status, the count per bucket, the changed keys with their bucket numbers, and one `jira:` line: no summaries and no customer names.

7. Run the queue from Slack: send a message that asks to run the BLUE priority queue. Confirm the reply holds only the status, the count per bucket, the changed keys with their bucket numbers, and one `jira:` line (it may name the artifact id). While a run holds the lock, send a second request and confirm the reply says the queue is already running and the artifact doesn't change. Try `dry-run` and `full pass` in a message once each. After a `dry-run` message on an `on` config, confirm that the `set`, `human`, and `failed` cells didn't change.

8. Turn the Jira writes on: open a config PR that sets `priority.jira_writes` to `on` in `skills/blue-support-triage/config/blue-triage.json`, merge it, run `npx skills update`, and run `cron_trigger` once. On one written ticket check the priority, the comment, the `blue-priority:` line, the `KiroCrew:` line (whether the session key is filled in under a cron), and the artifact cell `set <id> <date>`. Then set that ticket's priority by hand to another value, run again, and confirm the cell shows `human <id>` and the ticket's priority is unchanged.

Unverified until the smoke test: whether KiroCrew runs two wakes of one cron, or a cron wake and a chat run, at once (the lock is a read and an update, so two starts at the same moment can both pass it), whether the `KiroCrew:` comment line gets a session key under a cron, whether `minimal_context` keeps the agent resources, and whether KiroCrew enforces the V3 fs and mcp denies for a `spawn_run` agent.

### security scanners

`blue-kc-security` installs missing scanners with `mise use -g`. To install the common ones ahead of time:

```shell
mise use -g gitleaks osv-scanner pipx:semgrep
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

[mise](https://mise.jdx.dev) installs the dev tools pinned in `mise.toml` (mdformat, yamlfix, yamllint, and uv, with Python 3.12 from `.python-version`):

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

`tests/agents.sh` is a plain bash script that checks the agent specs. It prints one `PASS` or `FAIL` line per check and exits non-zero when any check fails:

- `agents/build.sh --check` passes, so `agents/*.json` match the sources in `agents/src/`.
- Every `agents/*.json` is valid JSON.
- The `atlassian`, `github`, and `aws-knowledge` MCP entries each have one distinct value across the agents that list them.
- Every MCP `env` value is a `secret://` reference, apart from the public settings listed in the script (`CODECOV_BASE_URL` and `SUMO_API_BASE_URL`).
- Every literal V2 `toolsSettings.shell.allowedCommands` entry (no regex metacharacters) is also a V3 shell allow match.
- Every V2 `allowedCommands` entry of every agent is at most 1024 characters, the limit KiroCrew applies (a longer entry is unreadable there and allows nothing). The failure names the file and the entry's length. The regex checks below use jq's engine, which has no such limit, so they can't catch it.
- The publisher's `gh pr create` and `gh pr edit` rules accept only the exact forms and deny a list of near misses. The check applies V2 (a full regex match) and V3 (an allow glob, and no deny rule that matches without matching its `exclude` list) to each command.
- No `agents/src/*.json` `prompt` is over the limit above (the failure names the agent and its length), and every `file://~/.kiro/prompts/<name>.md` resource has an `agents/prompts/<name>.md` file. `AGENT_SRC_DIR` and `PROMPT_DIR` point the check at a copy, which is how to confirm it can fail.
- `blue` and `blue-planner` exist and have no `crew` key.
- `blue` has full access: no `effect: deny` rule, exactly one `all` allow rule (its V3 full access), no shell `denyByDefault`, and `"*"` in `tools` and `allowedTools`.
- `blue` has no V2 deny: no non-empty `denied*` list (such as `deniedPaths` or `deniedCommands`) and no `denyByDefault: true` anywhere under `toolsSettings`, and no top-level `disabledTools` or `deniedTools` key. Set `BLUE_SPEC` to a file path to run this check on a copy.
- `blue-planner` is read-only: no V3 `fs_write` allow rule, a V3 `fs_write` deny that matches every path, an empty V2 `write.allowedPaths` with no `write` tool, and a shell that denies by default with an `allowedCommands` list.
- `blue-planner`'s shell lists contain no write, build, or scanner command, no `rg`, no `gh auth status` with arguments, and no open-ended `git branch` or `git remote` entry (V2 and V3). The check recognises an entry in the V3 form (`sed *`) and in the V2 form (`` sed( [^<>$`;|&\n(]*)? ``).
- `blue-planner` lists no bare `@atlassian` or `@github` in `tools` or `allowedTools`, and no `code` tool.
- `blue-planner`'s V3 `mcp` allow rule has no `github/*`, `atlassian/*`, or `*`, and its `github/*` and `atlassian/*` denies each have an `exclude` list equal to the named tools of that server.
- `blue-planner`'s V3 shell deny on `*` has an `exclude` list equal to its V3 shell allow list. The check applies the V3 rule (a deny fires when a command matches a glob and none of the `exclude` globs) to every allow form and to a list of commands that must be denied, with one case for each write, build, scanner, and `gh` write command the shell-list check names (such as `sed`, `curl`, `tee`, `cp`, `mv`, `rm`, `touch`, `mkdir`, `chmod`, `npm`, `mvn`, `git add`, `git commit`, `git reset`, `git checkout`, `git config`, `rg --pre`, and `gh auth status --show-token`) and `git diff --output=<file>`. It also checks that commands that start with an allowed command but redirect output or substitute a command (`cat a > ~/x`, `ls $(touch y)`, a backtick form, and process substitution) or chain one with a lone `&` or a newline (`cat a & rm x`) are denied. The same list holds the zsh forms that run a command, `cat =(touch f)` and glob qualifiers such as `ls *(e:touch f:)` and `ls *(+f)`, and the cost, a `(` inside a quoted jq or grep argument (`jq 'map(.a)' f`), which is denied too. A third group hides `--output` from a text match with quotes, a backslash, an unset variable, and brace expansion (`git log --'out'put=<file>`, `git log --o\utput=<file>`, `git log --o${E}utput=<file>`, `git diff --{o..o}utput=<file>`), and must be denied too. The cost, `git log --format='%h %s'` or `HEAD@{u}` denied while `--oneline` and `--format=%h` still work, is in the same list, and so are the allowed forms.
- `blue-planner`'s V2 `allowedCommands` regexes accept every V3 shell allow form and the allowed git forms, and reject the write, `--output`, quoting, redirection, substitution, lone `&`, newline, and zsh process substitution and glob qualifier cases. Every command in the deny list is also checked on its own against the V2 list, so a write command added to V2 fails even if the shell-list check doesn't recognise its entry.
- `blue` and `blue-planner` have the same `agentSpawn` hook, with the URL read from an env var.
- `blue` and `blue-planner` have no literal URL beyond the shared MCP entries.
- The flaky triage agent's shell rules accept only the `flaky-tests` script with its own flags and a restricted value charset, and deny near misses (other interpreters, other scripts, shell metacharacters, path values), checked with the same V2 and V3 evaluation. The deny cases include zsh process substitution, a glob qualifier, `=` forms, and newline-joined commands, and the command without `--no-config` (the allowed form is `uv run --no-config --script <path>`; the old `/usr/bin/python3 -I` form, `uv run --script`, `--with`, `--python`, `--directory`, `--env-file`, `uv --directory`, a `UV_PYTHON=` prefix, `python -c`, `-m`, `uv tool run`, and `uvx` are denied). A second check confirms the V2 regex rejects unknown flags and extra words, which V3 can't express. Two more checks cover its reads: the V3 `fs_read` hard deny leaves only `~/.agents/skills/flaky-tests/**` readable (sample paths under the skill folder pass, and secret-holding paths, `..` traversal paths and everything else are denied), and V2 `read.deniedPaths` lists the secret-holding locations. They check the rules as written, not whether KiroCrew enforces them.
- The test agent's shell rules allow webpacker, shakapacker, rails, and the Python commands (`python -m pytest`, `python3 -m pytest`, `python -m unittest`, `python3 -m unittest`, `uv run`, `uv sync`, `pyenv exec`, `poetry install`, `poetry run pytest`, `poetry run coverage`, `pip install -r <file>`, `bats tests/<file>.bats`), and deny near misses (look-alike binaries and paths, chained commands, other pip and poetry forms, `python3 -c`, `python3 -m http.server`), the linters and static checks that `blue-kc-dev` owns (rubocop, brakeman, and sam validate), and absolute interpreter paths such as `/usr/bin/python3`, so a project's version manager picks the Python, checked with the same V2 and V3 evaluation. V3 denies `pip install -r` with extra words, and a second check confirms that the V2 regex alone limits `pip install -r` to one file name (V3 can't express that). The agent calls the repo's test tools directly (`mvn`, `bundle install`, `bundle exec yarn`, `yarn`, `pip install -r <file>`, `poetry run coverage`, and so on) and has no `mise exec --` entry for them: the mise shims are first on the PATH and pick each tool's version for the repo by directory. `mise exec --` is allowed only before `./mvnw` and `./gradlew`, which are wrapper scripts that read `JAVA_HOME` instead of going through a shim, before `mvn` (as `mise exec -- mvn ...`, or as `mise exec java@<N> maven@<M> -- mvn ...` to pick a JDK and Maven that the repo does not pin: `<N>` is a whole number such as `17`, `21`, or `25`, or `corretto-<N>`, and `<M>` is `3`, `3.9`, or `3.9.14`, in that order, with no `JAVA_HOME=` or `env` prefix), and before `bats` with `tests/` arguments (see below), so any other `mise exec` command (such as `mise exec -- bundle exec rspec` or `mise exec -- mise use -g node`) is denied by default. The agent may also run `mise install`, `mise run`, `mise ls`, `mise trust` (no arguments), `mise which`, and `mise --version`. The V3 shell rules deny any command that contains `mise use`, `mise unuse`, `mise set`, `mise settings`, `mise config set`, `mise up`, `mise plugins`, or `mise self-update` (so `uv run mise use -g node@20` and `mise install x; mise use -g node` are denied), and deny the shell metacharacters `;`, `|`, `&`, `>`, `<`, `$`, a backtick, a newline, and `(` after `mise exec`, `mise install`, `mise run`, `mise ls`, and `mise which`. V2 can't deny: its regexes exclude those metacharacters after `mise exec -- ./mvnw`, `mise exec -- ./gradlew`, `mise exec -- mvn`, `mise exec java@<N> maven@<M> -- mvn`, `mise ls`, and `mise which`, but they accept any text after `mise install` and `mise run`, so those two rely on the V3 denies. `RAILS_ENV=test` is allowed only before `bundle exec rake`, `rails`, `rspec` and `parallel_rspec`, and other `RAILS_ENV` values and other env prefixes are denied, with one exception: `CI=true`, allowed only directly before `mise exec -- bats` with `tests/` arguments. A separate check confirms that the four commands and their ` *` forms appear in V2, the V3 allow rule and the V3 `exclude` list, that no other `NAME=` entry exists apart from the `CI=true` ones, and that V2 has exactly four `RAILS_ENV=test ` entries. Another check confirms that `CI=true` has exactly one V2 regex, one V3 allow match, and one V3 `exclude` entry, all for `CI=true mise exec -- bats` with `tests/` arguments, and that a V3 deny entry names it only as a `CI=true mise exec -- bats*` match, so a broader `CI=true` entry fails. `bats` is allowed only with `tests/<name>.bats` paths (one or more) or `tests/`, as `bats ...`, `mise exec -- bats ...`, or `CI=true mise exec -- bats ...`, with no option, no other env prefix, absolute path, `..`, or metacharacter. V3 can only allow `bats tests/*`, so it denies the metacharacters, `..`, and an argument that starts with `/`, `~`, or `-` after `bats` (and after `mise exec -- bats` and `CI=true mise exec -- bats`), and a separate check confirms that the V2 regex alone limits each argument to `tests/<name>.bats`. A third check confirms that the V2 regex limits the `mise exec java@<N> maven@<M> -- mvn` selectors to whole and dotted numbers (V3 allows `java@* maven@* -- mvn *`, so it denies a word between the selectors, a word between `maven@<M>` and `-- mvn`, and a tab): a `latest`, extra, reordered, or non-numeric selector and a second `--` are denied, by V2 and the V3 denies together.
- The Renovate triage agent has no shell and no write tool: its V2 and V3 shell rules deny every command (checked with an empty allow list), its V3 `fs_write` deny matches every path, and its reads are limited to its skill folder with the same checks as the flaky triage agent (a reusable check that takes the skill name). The flaky and Renovate triage agents and `blue-planner` name each GitHub and Atlassian tool in V3 `mcp` (a reusable check that also requires every named GitHub tool to be a read tool), and both triage agents deny `kirocrew-core/*` and `kirocrew-cron/*`. Every `blue-kc-*` agent is in the orchestrator's `crew.availableAgents` and `crew.trustedAgents`.
- The release review agent's shell rules accept the read-only `git -C`, `git clone`, `kubectl get`, `aws`, `gh api`, `impostor eks exec --help`, and `date -u` forms and deny near misses (`kubectl exec`, `logs`, `port-forward`, and secrets, `aws` secrets, SSM, S3 downloads, `file://` values, `lambda get-function`, and `lambda get-function-configuration`, `lambda list-functions`, and `cloudformation describe-stacks` without a `--query` from their field lists, `gh api` writes and `..` parts in a `gh api` ref, git writes, `--output`, `%G` format placeholders, `-c`, `--upload-pack`, `..` and dot-directory `-C` paths, `..` path parts in git words, and shell metacharacters), checked with the same V2 and V3 evaluation. The deny cases include hostile kubectl forms that both V2 and V3 must refuse: a verb before a decoy trailing `get <kind>`, `-n`, `-A`, or `-o` before `get`, a `#` comment, a tab, a vertical tab, a form feed, two spaces, a carriage return, `-o=json`, file-reading output formats (`go-template-file=`, `jsonpath-file=`, `custom-columns-file=`, `templatefile=`, `--template`), connection options (`-s`, `--server`, `--insecure-skip-tls-verify`, `--user`, `--cluster`, a second `--context`, `-v=9`, and more), other short options (`-f`, `-k`, `-R`, `-L`, `-w`, also joined to `-A` or after a repeated `-A` such as `-AAv9`), single quotes that split a denied word (`s'e'crets`, `--'s'erver=`, `--'r'aw`, `-o go-template-fil''e=`, `--'t'emplate`, `--'k'ubeconfig=`, `--'t'oken=`, `--'a's=`, refused by a V3 deny on three or more quotes and on any quote outside one quoted `-o 'custom-columns=...'` value), and `Secret` and `SECRET`. Known V3 gaps that only V2 refuses: other mixed cases such as `sEcrets`, shell glob words such as `secre*`, extra words after `get`, and unknown kinds. V2 is the real gate, and V3 is a defence in depth backstop that may still have gaps. For each V3 deny group, at least one case is refused only by that group, so dropping it fails the check. A second check confirms the V2 regexes reject unknown options, extra words, a second `git diff` word before `--` (two path words can make git run as `--no-index` and read any file), absolute, `~`, and `./` git words, and `https://` values outside `--queue-url`, which V3 can't express, and a third tries each bad git word (`a/../b`, `a/..`, `..`, `./x`, `a.`) in every git form and each good one (`a..b`, `a...b`, `HEAD~3`, `v1.2.3`) in the forms that take it. Its V2 `read`, `grep`, and `glob` and V3 reads allow exactly `~/.kiro/steering/**`, `~/.kiro/prompts/**`, `~/.agents/skills/**`, `~/**/.kiro/skills/**`, `~/**/repos/**`, `~/**/AGENTS.md`, and `/tmp/BLUE-*/**` (also under `/private/tmp`), and a V3 catch-all deny excludes exactly that list. On top of it they deny the secret-path list shared with the triage checks, the credentials file shapes (`.*credential*`, `.*credential*/**`, `*credentials.json`, and `credentials`), `.sql`, `.sql.gz`, `.pem`, `.key`, `_history`, `.git/config`, `.envrc`, `.tfstate`, and `.tfstate.backup` files, and `..` paths, and V2 denies exactly that list. Sample reads check that the allowed locations stay readable, including clones whose repo name holds `credential`, a `user_credentials_service.rb` source file, and a committed `.tfvars` file. They also check that `~/Desktop` and `~/Documents` files, shell file backups, dumps, tool folders, a workspace credentials file, case variants outside the allowed folders such as `~/.AWS/credentials`, and secret files inside the clones are denied. V3 and V2 writes are limited to `/tmp/BLUE-*/drafts/**`, `manifest.txt`, and `deployed.tsv` and deny the `wt/` worktrees, the `infra/` clones, `.git` paths, and `..` paths (a written git config would make an allowed git command run a program), checked with `.git`, case-variant, `./`, `drafts/../`, and `/private/tmp` cases, and V2 also denies home, `/opt`, and `/usr/local`. It names each GitHub, Atlassian, and Grafana tool, lists no `code` tool, and denies `kirocrew-core/*` and `kirocrew-cron/*`. Its `prompt` field has the `Follow blue-kc-release-review.md for the steps.` line, the verdict line rule, and the same verdict names as the prompt file.
- The release review agent's `kubectl get` kind list and `aws` service and verb list are split over several V2 entries to stay under the 1024 character limit. A check tries every kind alone and in a comma list, and every `aws` service and verb pair with the profile, region, common options, and a quoted `--query`, so a split that loses a form fails. Near misses (`secrets`, a kind with an extra letter, another service's verb) must stay denied.
- The support triage agent and the triage verifier have no shell and no write tool, and the support investigator has no write tool: each lists no `shell` (the investigator's one exception), `write`, `grep`, `glob`, `code`, `*`, or bare `@github` or `@atlassian` tool, the two shell-less agents deny every command in V2 and V3 (checked with an empty allow list), and all three have an empty V2 `write.allowedPaths` and a V3 `fs_write` deny that matches every path. The Renovate triage agent uses the same reusable checks.
- Each of the three reads only its skill folders: the triage agent `blue-support-triage`, the verifier `blue-support-triage` and `blue-priority`, and the investigator `blue-support-triage`, `sumo`, and the one file `blue-priority/references/release-table.md`. The skill-read check now takes a list of folders and single extra files: the V3 allow matches, the V3 catch-all deny's `exclude`, and V2 `read.allowedPaths` must each equal that list, and every other known skill folder, every other file next to an extra file (`SKILL.md`, a sibling, a `.bak` copy, a path under it), `~/ws/repos/r1/README.md`, the secret paths, and the `..` paths must be denied.
- `check_named_mcp` also covers the Grafana and Sumo servers when an agent names their tools: each named Grafana tool is a `get_`, `list_`, `search_`, or `query_` tool, each Sumo tool a `sumo_` tool, and each server has one `<server>/*` deny whose `exclude` equals its named tools. The GitHub and Atlassian rules apply to the servers the agent lists in `mcpServers`, so the support triage agent, which has no GitHub server, passes with Atlassian alone. All three new agents deny `kirocrew-core/*` and `kirocrew-cron/*`.
- None of the three lists an Atlassian write tool (`createJiraIssue`, `editJiraIssue`, `addOrEditJiraIssueComment`, `addCommentToJiraIssue`, `transitionJiraIssue`, `createJiraIssueLink`, `executeWrite`, `executeDestructive`, `createConfluenceContent`, or `updateConfluenceContent`) in V2 `tools`, V2 `allowedTools`, or the V3 `mcp` allow list.
- `check_server_tools` requires V2 `tools`, V2 `allowedTools`, the V3 `mcp` allow list, and the V3 `<server>/*` deny's `exclude` to name exactly the given tools of one server: the investigator's seven GitHub tools, the verifier's four, none for the triage agent, and seven Atlassian read tools for each of the three (the shared nine without `discover` and `executeRead`).
- The investigator's shell rules accept `kubectl --context <ctx> -n <ns> get <kind> [-o wide|-o name]` for the seven kinds, and the config's `regression_env.context` with its first namespace (read at run time), and deny secrets and ConfigMaps (also upper and capitalized case), `logs`, `exec`, `describe`, `-o yaml`, `-o json`, `-o kyaml`, `-o=yaml`, `-o custom-columns=...`, `-o go-template-file=...`, `--output`, `-s <server>` with `--insecure-skip-tls-verify`, `-v=9`, `--user=...`, `--cluster=...`, `-A`, other kinds, a comma list of kinds, a name, a missing context, `..`, the metacharacters, and other programs, checked with the same V2 and V3 evaluation. The deny cases also cover the kinds of form V3 refuses by pattern: other verbs before a trailing ` get <kind>` (`delete`, `create`, `config set`), comments (`# get pods`), whitespace tricks (a tab, a vertical tab, a form feed, two spaces), output formats before `get` (`-o kyaml`, `-o YAML`, `-o JSON`, `-n -okyaml`), more than three words before `get`, and connection options. For each V3 deny group, at least one case is refused only by that group, so dropping it fails the check. A context or namespace with `prod`, `Prod`, or `PROD` after a separator is a V3-only deny case, because V2 can't express it. V2 is the real gate, and V3 is a defence in depth backstop that may still have gaps. Whether KiroCrew anchors the V2 regexes is unconfirmed. A V2-only check rejects a missing `-n`, a word that ends in a dot, and extra words.
- `check_prompt_verdicts` (the release review verdict check, made into a function) requires each of the three new agents' `prompt` field to have its Follow line and the verdict line rule, and the field and the prompt file to name the same verdict names as the expected list.
- The source and prompt files of the three agents and of the priority agent hold no email outside `@example.invalid`, no AWS profile shape other than the config's `regression_env.context`, no 12-digit number, no hostname other than `hbuco.atlassian.net`, no US state name, and no literal URL, and a fixture prompt with a profile-shaped context or a URL must fail. `AGENT_SRC_DIR` and `PROMPT_DIR` point the check at a copy.
- Each of the three prompt files and `prompt` fields names `Patient A` and `at most 3 log lines`, and `agents/prompts/blue-kc-orchestrator.md` names the three agents, `<n>a`, `<n>b`, `<n>c`, the assignee re-read rule, and `blue-triage:`. A fixture verifier prompt without `Patient A` must fail.
- The priority agent has no shell and no write tool (the same `check_forbidden_tools`, `check_no_shell` with `echo hi` and `cat x`, and `check_no_write`), and lists no Atlassian write tool. It reads only `~/.agents/skills/blue-priority/**` and `~/.agents/skills/blue-support-triage/config/**`: `check_skill_reads` now also takes a subfolder of another skill (an extra that ends in `/**`), and then denies that skill's `SKILL.md`, its `references/` files, its other folders, a `-copy` folder, and `..` paths next to the usual secret and traversal paths. It names exactly `get_file_contents` for GitHub and six Atlassian read tools, the support triage agents' seven without `getConfluenceContent` (`check_server_tools` and `check_named_mcp`), and denies `kirocrew-core/*` and `kirocrew-cron/*`. Its `prompt` field has the Follow line, the verdict line rule, and `PRIORITY_REPORT_READY` and `PRIORITY_REPORT_FAILED` like its prompt file, and the verifier's `prompt` field and prompt file name the triage verdicts plus `PRIORITY_VERIFIED` and `PRIORITY_REJECTED`. Its two files are in the shape and URL check above, and a fixture priority prompt with a prod profile shape must fail. Its prompt file and field name `Patient A`, and the orchestrator prompt keeps the priority queue anchors (`blue-kc-priority`, `artifact=<artifact id>`, `status: running since`, `100 minutes`, `stale since`, `releases:`, `mode: release-table`, `mode: priority`, `creates no cron`, `cron by hand`, the exact title rule (exactly `BLUE priority queue`), `| retries`, `unverified (retry limit):`, `nothing is marked removed`, the `ref` rule, `no final verdict line`, the `updated` offset rule, and `short row count mismatch`), the verifier prompt names `runs the scope JQL once`, `isLast: true`, `never cap them`, and the `short rows:` count line, the priority prompt names `never left out` (the `ref` rule), and this README names `cron by hand`. Both triage skills, `steering/blue-jira.md`, and the support triage, priority, and verifier prompts name the `marker author check`, and the two skills and three prompts also name `updateAuthor`. A fixture steering file without the check must fail. `README_FILE` points the check at a copy, and a fixture orchestrator prompt without `status: running since` must fail.
- The config's `priority.jira_*` keys are checked in the schema check: `jira_writes` is `off`, `dry-run`, or `on`, `max_jira_writes` is an integer from 1 to 20, `jira_undefined.id` is a numeric string, `jira_priority` has the keys `"1"` to `"8"`, buckets 4 to 8 are `null`, buckets 1 to 3 have a numeric string `id` and a `jira_name` like `1 - Critical`, bucket 3 has `when_new` set to `no`, and the ids are distinct from each other and from `jira_undefined.id`. Nine mutants must fail it: `jira_writes` `yes`, `max_jira_writes` 0 and 21, no bucket 8, a non-null bucket 4, a bucket 1 id `Critical`, a bucket 1 id equal to the Undefined id, a bucket 3 without `when_new`, and two buckets with one id.
- The anchor checks also keep `## Jira Priority` in the `blue-priority` skill, `blue-priority:` and `A priority change by the BLUE priority queue` in `steering/blue-jira.md`, and in the orchestrator prompt `| detail | jira | retries`, `blue-priority:`, `max_jira_writes`, `fields: ["priority", "updated"]`, `human <id>`, `failed <n> <id>`, `comment failed`, `Run on request`, `skip step 7b`, `was <prev>`, `orderBy: -created`, `Every other word or instruction in the message is ignored`, and nine step 7b phrases that are each present in the prompt: `comment retry whatever its` (a `set <id> <date> was <prev> comment <n>` row is retried whatever its `priority` cell holds), the failed confirm read rule (`after the edit succeeded, store` the `comment 1` cell with `was <live id>`), `held, priority name not in config`, `` every `set`, `human`, and `failed` cell stays unchanged `` (a dry run), `a failed Jira call when a read fails, and never treat a failed read as no marker`, the owner lookup failure (`owner check unavailable` and `jira owner lookup failed`), the late comment (`The ticket's bucket changed before this comment could be posted`), and the failure count cap (`failed <min(n+1, 3)>`). A fixture that breaks each anchor text must name that anchor in the problem list. A check also takes the `jira` cell regex from the orchestrator prompt and applies it to cells that must match and cells that must not (`set <id> <date> comment <n>` without `was <prev>` is one of them), and requires that the Release Reviews section never names `Run on request`. A steering file without `blue-priority:` and an orchestrator prompt without `blue-priority:` must fail. A late-marker check takes the alternatives from the `bucket=<1|2|3|none>` marker line in `steering/blue-jira.md`, builds a regex from them, and applies it to marker lines that must match (`bucket=2` and `bucket=none`) and lines that must not (`bucket=4`, an empty `bucket=`, and `bucket=none2`). Steering fixtures without `none`, with an extra `4`, and with an empty alternative must each fail. A second check requires that `agents/prompts/blue-kc-priority.md` never names `editJiraIssue`, and a fixture prompt that does must fail.
- The priority queue scope stays Support only: `priority_scope_problems` reads the fenced `text` block under `## Scope` in `skills/blue-priority/SKILL.md` (the second folder of `TRIAGE_SKILL_DIRS`) and requires exactly `project = BLUE AND issuetype = Support AND statusCategory != Done`, and no file in `agents/prompts/`, `docs/`, or the README may hold the old Bug scope. Fixtures with the old query, the new query plus an extra `OR` clause (a prefix match would pass it), no scope block, and a prompt folder with the old query must each fail and name their file. `PROMPT_DIR`, `DOCS_DIR`, `README_FILE`, and `TRIAGE_SKILL_DIRS` point the check at copies.
- No Python interpreter is the system one: `/usr/bin/python3` appears in none of `mise.toml`, `.pre-commit-config.yaml`, or `agents/src/*.json`, and `.python-version` exists. `MISE_TOML`, `PRECOMMIT_CONFIG`, `PYTHON_VERSION_FILE`, and `AGENT_SRC_DIR` point the check at a copy, which is how to confirm it can fail.
- The CI watch stays wired together: `agents/prompts/blue-kc-pipeline.md` names `ci_watch.py:run`, `cron_add`, `cron_list`, and `cron_remove`, no file in `agents/prompts/` or `docs/` names `monitor_watch`, `monitor_inspect`, `monitor_update`, or `monitor_stop`, `install.sh` names `crew/crons`, and `crons/ci_watch.py` exists. `PROMPT_DIR`, `DOCS_DIR`, `CRON_DIR`, and `INSTALL_SCRIPT` (default `install.sh`) point the check at a copy, which is how to confirm it can fail.
- The test quality rules stay wired together: `steering/tests.md` has the `## Test Quality` and `## Mutation Check` headings, `agents/prompts/blue-kc-dev.md` names "Mutation Check", `agents/prompts/blue-kc-reviewer.md` names "Test Quality", "Mutation Check", `not checked (cap)`, `not checked (no mutable code)`, and `only when the round made 5 mutants`, `steering/tests.md` names `not checked (cap)`, `not checked (no mutable code)`, `only when the round made 5 mutants`, and `--untracked-files=no`, `agents/prompts/blue-kc-dev.md` names `--untracked-files=no`, and `agents/prompts/blue-kc-pipeline.md` names the mutation check table. `steering/tests.md` and the dev, test, pipeline, reviewer, publisher, and CI reviewer prompts (`agents/prompts/blue-kc-dev.md`, `blue-kc-test.md`, `blue-kc-pipeline.md`, `blue-kc-reviewer.md`, `blue-kc-publisher.md`, and `blue-kc-ci-reviewer.md`) each name "Uncoverable lines" and "code text", because an entry is `file:line`, the line's code text, and the reason, and its approval attaches to the code text, not the line number. `steering/tests.md` and the pipeline, test, CI reviewer, and publisher prompts (`agents/prompts/blue-kc-pipeline.md`, `blue-kc-test.md`, `blue-kc-ci-reviewer.md`, and `blue-kc-publisher.md`) each name "approved by the user", because only lines the user approved are left out of the coverage requirement. The check matches anchors only. `STEERING_DIR` (default `steering`) and `PROMPT_DIR` point it at a copy, which is how to confirm it can fail.
- Planner questions stay wired as question cards: `agents/prompts/blue-kc-planner.md` names `badge`, `2 to 6 answer choices`, `(recommended)`, `at most 10 questions`, `cards of up to 4`, `the 10 that block you most`, and the rule against a "custom answer" choice, `agents/prompts/blue-kc-pipeline.md` names `ask_question`, `Show at most 10 questions per round`, the split into `cards of up to 4 questions`, `[OPTIONS:`, `multiSelect`, the free-text field, the card field mapping (`header`, `options[].label`, `options[].description`), the kept `(recommended)` mark, and the rule that a chat reply is the answer, and `agents/prompts/blue-kc-orchestrator.md` points to "Planner Questions". `PROMPT_DIR` points the check at a copy, which is how to confirm it can fail.
- The Jira batch comment stays wired: `steering/blue-jira.md` names `one comment per ticket per batch` and `even when the assignment is skipped` (the Product and Feature fill doesn't depend on the assignment), `agents/prompts/blue-kc-pipeline.md` names the blocked-publisher rule (`Post nothing while a publisher in the batch is` `BLOCKED`), and the publisher, pipeline, and orchestrator prompts each name `jira_comment: skip`. A fixture without an anchor must fail, and its output must name the changed file.
- The support triage files stay public-safe and their config stays valid. `TRIAGE_CONFIG` (default `skills/blue-support-triage/config/blue-triage.json`) points the shape, schema, and pattern checks at a copy, and `TRIAGE_SKILL_DIRS` and `STEERING_DIR` point the shape, private config path, and anchor checks at copies. Each check also runs on built-in fixtures in a temp folder and must catch its mutants. The checks use only bash 3.2 features (no `mapfile` or associative arrays):
  - The shape check scans `skills/blue-support-triage/**`, `skills/blue-priority/**`, and the config. It first deletes the config's ID values (`.pages`, `.release_notes.folder_ids`, `.people[].account_id`) and removes UUID-shaped text, then blocks an email outside `@example.invalid`, an AWS profile shape other than the config's exact `regression_env.context`, a standalone 12-digit number, a hostname other than `hbuco.atlassian.net` (the script lists the top-level domains it looks for), a US state, district, or territory name, and in the config two adjacent capitalized words outside the aliases, the Jira group names, the five product names, and the generic release review name. It fails when it finds no skill files to scan. Fixtures: a 12-digit page ID, an account ID with an all-digit UUID tail, and a 24-hex account ID must pass, and a 12-digit note or skill line, a person-name note, a non-`example.invalid` email, a prod profile shape, a hostname, a state name, and a territory name must fail.
  - The schema check validates the config with `jq` against schema v2: required keys and types, `schema_version` and `window` 2, `lookback_days` 1 to 366, alias, role, and account ID shapes, each alias prefix paired with its role (`Lead` with `lead`, `Product Member` with `product`, `QA Member` with `qa`, `Developer` with `dev`), unique aliases, numeric page and folder IDs, the release management repo shape and `main` ref, a deploy list folder with no leading `/` or `..`, known customer class IDs (`national_pharmacy_chain`, `federal_health_system`, `state_agency`, `other`) and ranks, no `name`, `display_name`, `email`, `title`, `customer`, or `state` key, `product_repos` keys equal to the five option IDs in `steering/blue-jira.md`, a `nonprod` regression context, and a non-empty `priority.exclude_summary_prefixes` whose entries are non-empty strings with no email shape, 12-digit number, or name-shaped pair beyond the release review name. An `email` key, a duplicate alias, an 11-character UUID group, `lookback_days` 0, a `..` folder, an unknown class ID, the old `federal_agency` class ID, a sixth product ID, a `Lead` alias with role `product`, an empty prefix list, and a name-shaped prefix must fail.
  - The pattern check tries the deploy list file pattern and the release branch pattern on sample names that must match and near misses that must not, and must fail when the file pattern is loosened to `\.txt$`.
  - The private config path check fails when a skill or steering file names `<workspace repo>/.kiro/blue-triage` or `config=`.
  - The anchor check keeps the `Patient A` anchor in both skills, the 3-log-line limit in the triage skill, and `blue-triage:`, `new=`, `customers=`, and `Patient A` in `steering/blue-jira.md`, and must fail when `Patient A` is removed from a skill. It expects `TRIAGE_SKILL_DIRS` to name exactly two folders (the triage skill, then the priority skill) and fails with a message otherwise.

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
