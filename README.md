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

`./install.sh` also copies every `agents/*.json` file into `~/.kiro/agents` and every `agents/prompts/*.md` file into `~/.kiro/prompts`, with the same backup and stale-copy handling as steering files. Set `KIRO_AGENTS_DIR` or `KIRO_PROMPTS_DIR` to use other target dirs.

### generated agent specs

`agents/*.json` are generated from the sources in `agents/src/`. Don't edit them by hand. Edit the sources, rebuild, and commit the sources and `agents/*.json` together. The generated files stay committed because Kiro and `install.sh` read them.

```shell
agents/build.sh          # write agents/*.json
agents/build.sh --check  # fail with a diff if agents/*.json don't match the sources
```

- `agents/src/<agent>.json` is one agent's spec. It holds everything specific to that agent: model, prompt, hooks, `resources` extras, tool lists, V2 `toolsSettings`, and V3 `permissions.rules`.
- `agents/src/fragments/` holds the blocks that several agents share byte for byte: one file per shared MCP server entry in `mcp/`, the common `resources` globs in `resources.json`, and the read-only git `allowedCommands` in `shell-git-read.json`.
- In a source, `{"$include": "<fragment>"}` is replaced by `agents/src/fragments/<fragment>.json`, and `{"$splice": "<fragment>"}` inside an array is replaced by the elements of that fragment's array.

The build fails on an unknown fragment, and on any `agents/*.json` file that has no source in `agents/src/`. `install.sh` copies only `agents/*.json`, not subdirectories, so nothing in `agents/src/` is installed. The build needs bash and jq 1.6 or later (tested with jq 1.8.1, `brew install jq`).

| Agent | Model | Role |
| -- | -- | -- |
| `blue-kc` | `claude-sonnet-5.5` | Main KiroCrew agent and the only one that delegates. Does ops and research work, and runs the pipeline with `spawn_run` |
| `blue-kc-planner` | `claude-opus-5.5` | Investigates, asks clarifying questions, and returns an implementation plan to `blue-kc`. No write tool, read-only shell, never spawns agents |
| `blue-kc-dev` | `claude-sonnet-5.5` | Implementer: runs pre-commit and the repo's local checks (linters, formatters) before it commits, then commits, and never pushes or opens PRs, with the workflow in `agents/prompts/blue-kc-dev.md`. Only the atlassian, aws-knowledge, github, and opentofu MCP servers |
| `blue-kc-reviewer` | `claude-opus-5.5` | Read-only check of the branch diff against the original task and plan, for anything missed or problematic |
| `blue-kc-security` | `claude-opus-5.5` | Read-only security review of the diff, with scanners. Runs only when the diff touches application or infrastructure files |
| `blue-kc-test` | `claude-haiku-5.5` | Runs the repo's tests and coverage checks without editing files, only when the repo has tests (see the [test gate](agents/prompts/blue-kc-pipeline.md)) |
| `blue-kc-publisher` | `claude-sonnet-5.5` | The only agent that publishes the branch and opens the PR, then does the Jira post-PR steps. No file-write tool, shell limited to read-only git, publishing `BLUE-` branches, the two rebase commands `git rebase -S origin/main` and `git rebase --abort`, `gh pr view`, `gh pr list`, and `gh auth status`. Before the first push it rebases onto `origin/main` only when the branch and `origin/main` changed no common files, and otherwise returns `BLOCKED`. It opens the PR with the GitHub MCP `create_pull_request` and uses `update_pull_request` only for later edits. For a published branch it never rebases, and uses `update_pull_request_branch` only after its push, when its prompt asks for it and gives the reason (the branch is N behind `main` and a rebase would need a force-push). Preference: a linear history, with a merge commit only when it is the simplest solution. Only the atlassian and github MCP servers |
| `blue-kc-ci-reviewer` | `claude-haiku-5.5` | Reads GitHub checks, Jenkins builds, and Codecov coverage for the PR |

### runtimes

| Runtime | Entrypoint and orchestrator | Planner | Implementer | Stage agents |
| -- | -- | -- | -- | -- |
| KiroCrew | `blue-kc` | `blue-kc-planner` | `blue-kc-dev` | `blue-kc-reviewer`, `blue-kc-security`, `blue-kc-test`, `blue-kc-publisher`, `blue-kc-ci-reviewer` |

After `./install.sh`, restart KiroCrew and confirm all eight `blue-kc*` agents appear in `~/.kiro/crew/mcp-gateway/agents/`. Rerunning `./install.sh` also removes copies in `~/.kiro/agents` of files deleted or renamed in this repo.

### Kiro CLI V2 and V3 settings

Every agent file carries two sets of limits:

- `toolsSettings` and `allowedTools`, read by Kiro CLI V2 and by KiroCrew's gate. KiroCrew enforces shell limits only through `denyByDefault: true` plus `allowedCommands`. Keep each `allowedCommands` entry to one command.
- `permissions.rules`, read by Kiro CLI V3, which ignores `toolsSettings` and `allowedTools`. V3 also checks a sub-agent's tool calls against the parent's rules, so `blue-kc`, the only agent that spawns others, has no shell deny rules: they would block `blue-kc-dev` too. Shell commands an agent doesn't allow ask for approval.

Edit both sets in `agents/src/<agent>.json` when you change an agent's limits, then run `agents/build.sh`. The exception is a set of GitHub deny rules, described under [Identical atlassian, github, and aws-knowledge entries](#identical-atlassian-github-and-aws-knowledge-entries). A V3 launch rewrites agent files it upgrades. Those are the copies in `~/.kiro/agents`, and the next `./install.sh` overwrites them, so turn off the automatic upgrade:

```shell
kiro-cli settings chat.enableAutoAgentUpgrade false
```

V3 shell, web, and MCP patterns treat `*` as the only wildcard: the [Kiro permissions docs](https://kiro.dev/docs/permissions) say `**`, `?`, and character classes aren't supported there. So `?` and `[` are literal characters in these rules, and the publisher's `*?*` and `*[*` denies block commands that contain them. V3 can't deny a literal `*`, because the docs describe no escape syntax. That gap is small. The shell turns a `*` into file names from the working directory, the allow patterns keep the `BLUE-<n>` prefix fixed, and the V2 regexes exclude `*`, `?`, and `[`, so they are the real gate. V3 also can't require a character after the `BLUE-<n>` prefix, so it accepts a few head names that V2 rejects, such as `BLUE-0` alone. They still start with the prefix.

After `./install.sh`, smoke test the publisher once (`git status`, then `gh pr list`) to confirm the V3 rules don't block every command. This is unverified offline.

### pipeline

`blue-kc` runs every stage with `spawn_run`, because KiroCrew refuses in-chat handoff to agents that define their own MCP servers or shell limits. No other agent spawns anything:

```text
blue-kc-planner (questions, plan) -> blue-kc (relay to user, get approval) -> blue-kc-dev (implement, commit)
  -> blue-kc-reviewer + blue-kc-security -> blue-kc-test -> blue-kc-publisher (publish, PR) -> blue-kc-ci-reviewer
```

`blue-kc-security` runs only when the branch diff touches application or infrastructure files (Spring, Rails and Ruby, JavaScript and TypeScript, Flux and Kubernetes, Terraform and OpenTofu, Dockerfiles, Jenkinsfiles, GitHub workflows). `blue-kc` checks this before stage 4, using the gate in [agents/prompts/blue-kc-pipeline.md](agents/prompts/blue-kc-pipeline.md). Docs, Markdown, agent config, and steering changes skip it.

`blue-kc-dev` owns pre-commit, linters, and formatters. It runs the repo's local checks before it commits and fixes failures, and reruns them on every fix-loop pass. `blue-kc-test` runs unit, integration, and UI tests and coverage only, and only when the repo has tests (test directories, or files such as `*.test.*`, `*_spec.rb`, `*Test.java`, `*.tftest.hcl`, found at any depth). The test gate is repo-level, not diff-level, and `blue-kc` applies it before stage 5 using [agents/prompts/blue-kc-pipeline.md](agents/prompts/blue-kc-pipeline.md). A repo without tests skips stage 5 and goes straight to the PR stage. CI review is unaffected.

The verdicts, fix loops, and what each stage prompt must include are in the same file. Only `blue-kc` loads it.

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

`blue-kc` runs two AWS MCP servers, one per AWS profile: `aws-pmp-nonprod` uses `ah-nonprod-pmp@hd-pmp-developer`, and `aws-pmp-prod` uses `ah-prod-pmp@hp-pmp-developer`. Both servers run with `--read-only`. Both profiles must exist in `~/.aws/config`.

#### KiroCrew secrets vault

The agent specs (`blue-kc`, `blue-kc-planner`, `blue-kc-dev`, and the stage agents that have MCP servers) read MCP credentials from the KiroCrew secrets vault instead. Their MCP `env` values use `secret://NAME`, for example:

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

`blue-kc` also has an `agentSpawn` hook that downloads the steering file at spawn. Kiro doesn't expand `${VAR}` in hook commands, so the command runs through `zsh -c` with single quotes. zsh sources `~/.zshenv`, which must define `BLUE_STEERING_URL` and `GH_TOKEN`.

#### Identical atlassian, github, and aws-knowledge entries

Every agent spec that lists the `atlassian` MCP server (`blue-kc`, `blue-kc-planner`, `blue-kc-dev`, `blue-kc-reviewer`, `blue-kc-security`, and `blue-kc-publisher`) uses one identical `atlassian` entry: the same `command`, `timeout`, and `args`, including the full read and write OAuth scopes. `mcp-remote` starts one process per distinct arg set, and all of them share one token store (`~/.mcp-auth/mcp-remote-v1`) and one callback port. Identical entries mean one process, one sign-in, and one token for all agents.

The `github` entry (`blue-kc`, `blue-kc-dev`, `blue-kc-planner`, `blue-kc-reviewer`, `blue-kc-security`, `blue-kc-publisher`, and `blue-kc-ci-reviewer`) and the `aws-knowledge` entry are identical for the same reason: KiroCrew refuses to run an agent as an in-chat helper when its MCP server entry differs from the copy the chat's agent loads. The `github` entry enables the `default`, `actions`, `code_security`, `dependabot`, and `secret_protection` toolsets, has no `X-MCP-Readonly` header, and sends `X-MCP-Features: mcp_apps_disable_form_deferral`. By default the GitHub MCP Apps feature makes `create_pull_request`, `update_pull_request`, and `issue_write` open an interactive form instead of acting (form deferral), so an unattended agent never creates the PR. That feature flag makes those tools execute directly and keeps the result views. See [github-mcp-server PR #2921](https://github.com/github/github-mcp-server/pull/2921) and the [server configuration docs](https://github.com/github/github-mcp-server/blob/main/docs/server-configuration.md). Unverified until a first run confirms that the hosted server honors the header.

The deny rules on `github/actions_run_trigger` and the `github/update_*_alert` tools in `blue-kc.json` and `blue-kc-dev.json` exist only in V3 `permissions.rules`, because the V2 `allowedTools` entries `"*"` and `"@*"` can't exclude single tools. A `disabledTools` key is deliberately not used, since it would make the `github` entry in those two specs differ from the others again. Because V3 checks a sub-agent's tool calls against the parent's rules (see above), the `blue-kc` denies also apply to every run it spawns.

`blue-kc-dev.json` has two more V3-only deny rules that stop it from publishing: the shell commands `git push`, `gh pr create`, and `gh pr merge`, and the GitHub tools `create_pull_request`, `push_files`, `create_or_update_file`, `delete_file`, `create_branch`, `merge_pull_request`, `update_pull_request`, `update_pull_request_branch`, `create_repository`, and `fork_repository`. Under Kiro CLI V3 these denies block the direct commands and tools, because deny beats the allow-all rule. They are not a complete lock. Known gaps: `git -C <path> push` (the shell denies match the command text), `sh -c` wrappers, `gh api` writes, and `gh pr edit`. The GitHub tools that write issues, comments, and reviews aren't denied either. Under V2 and KiroCrew's gate, which read only `toolsSettings` and `allowedTools`, nothing but the `blue-kc-dev` prompt (`agents/prompts/blue-kc-dev.md`) stops it from pushing.

`blue-kc-publisher.json` has a V3 `mcp` deny on `atlassian/*` that excludes the 11 atlassian tools it names, built like the `github/*` deny above. It opens a PR with the GitHub MCP `create_pull_request` tool, not with `gh pr create`, so no shell form can read a local file into a public PR body (`--body-file`, `-F`). The shared `github` entry's `X-MCP-Features` header keeps the tool from returning a form. If it returns a form anyway, the prompt stops with `BLOCKED` and names the header. The shell keeps only `gh pr view`, `gh pr list`, and `gh auth status` for `gh`.

The publisher's only rebase commands are the exact strings `git rebase -S origin/main` and `git rebase --abort`, in both V2 and V3, with no extra arguments allowed. Its GitHub write tools are `create_pull_request`, `update_pull_request`, `update_pull_request_branch`, `add_issue_comment`, and `add_reply_to_pull_request_comment` (CodeRabbit thread replies, see `steering/coderabbit.md`). Its prompt (`agents/prompts/blue-kc-publisher.md`) runs `git fetch origin`, compares `git diff --name-only origin/main...HEAD` with `git diff --name-only HEAD...origin/main`, rebases only when the two lists share no file, and returns `BLOCKED` on an overlap, a conflict (after `git rebase --abort`), or a signing failure. A textually clean rebase can still change what the reviewer approved, which is why an overlap goes back to `blue-kc-dev`. After a PR exists, it never rebases, amends, force-pushes, or creates a merge commit with `git merge` or `git pull`. A published branch is never left behind `main`: `blue-kc` has the publisher call `update_pull_request_branch` (a merge commit on the remote branch only, accepted because a rebase would need a force-push) when `blue-kc-dev` reports `Behind main: <N>` above 0 or `blue-kc` finds the branch behind. It does this only when the prompt asks for it and gives the reason, and only after its own push: it calls the tool once `git log origin/<branch>..HEAD` prints nothing, because a push after the update is refused as non-fast-forward. It reports the `origin/<branch>` short hash afterward. `blue-kc` runs `blue-kc-ci-reviewer` once on the new head, allows at most one more update if the branch is still behind, then reports the count and stops. A merge conflict returns `BLOCKED`, and the user decides on a rebase and force-push. The prompt also checks that a branch is unpublished (`gh pr list --head <branch> --state all` shows no PR and `git rev-parse --verify --quiet origin/BLUE-<n>-<name>` fails) before it rebases. Its `git rev-parse` rule allows only `git rev-parse HEAD`, `git rev-parse --short HEAD`, and that exact `--verify --quiet origin/BLUE-<n>-<name>` form. At the start of a fix round on a published branch, `blue-kc-dev` runs `git fetch origin` and `git merge --ff-only origin/<branch>` (a fast-forward, not a merge commit) so its commits go on top of anything the publisher or GitHub added, and reports `BLOCKED` if that is refused. `blue-kc-dev` keeps its V3 deny on `update_pull_request_branch`, and no `blue-kc-dev` deny blocks `git rebase`, `git fetch`, or `git merge --ff-only`, so it can rebase or amend an unpublished branch. It rebases a published one only when the user approved a force-push, which the user runs. Signing a rebase needs the gpg agent reachable from the publisher's shell. That is unverified until a first run.

The publisher can still put a local file into public GitHub text: `add_issue_comment`, `add_reply_to_pull_request_comment`, `create_pull_request`, and `update_pull_request` publish any text they are given, and it has the `read`, `grep`, and `glob` tools. Its prompt must never read or quote files outside the repo, and must put only PR facts in GitHub text.

`blue-kc-reviewer` may run the CodeRabbit CLI, which uploads the diff to CodeRabbit, including another repo's diff through `--dir`. Its V2 shell rule allows `coderabbit review --agent` only with `--committed`, `--uncommitted`, `--include-untracked`, `--light`, `--base`, `--base-commit`, and `--dir`, plus `coderabbit auth status` (with or without `--agent`), `coderabbit --version`, and `coderabbit review --help`. `--config`, `-c`, and `--api-key` are blocked, because they upload a local file or pass a key. V3 can't whitelist flags, so a V3 `shell` deny on `*--config*`, `* -c*`, and `*--api-key*` backs up the V2 regex. Login and logout aren't allowed.

The server entries no longer limit what a read-only agent can do. That limit comes from each agent's tool allowlist (`tools` and `allowedTools` for V2, `permissions.rules` for V3) and its prompt. The read-only agents (`blue-kc-planner`, `blue-kc-reviewer`, `blue-kc-security`, and `blue-kc-ci-reviewer`) name each GitHub tool they may use (for example `@github/get_commit` and `github/get_commit`) instead of granting `@github` or `github/*`, and each carries a V3 deny rule on `github/*` that excludes those names, so any other GitHub tool is blocked. V3 evaluates deny before allow. Each of them lists the same GitHub tools in `tools`, in `allowedTools`, and in its V3 `mcp` allow rule, and the agents that use `aws-knowledge` list `@aws-knowledge` in both V2 lists as well. `blue-kc-reviewer` and `blue-kc-security` don't get the whole `atlassian` server: they name nine read tools (`atlassianUserInfo`, `discover`, `executeRead`, `getAccessibleAtlassianResources`, `getConfluenceContent`, `getJiraIssue`, `listJiraIssueComments`, `searchConfluence`, and `searchJiraIssuesUsingJql`) in `tools`, `allowedTools`, and the V3 `mcp` allow rule, plus a V3 `atlassian/*` deny that excludes those names. Keep these entries byte-identical across the specs. Each one lives once, in `agents/src/fragments/mcp/<server>.json`, and `agents/build.sh` copies it into every agent that includes it. If one spec's entry differs, that agent is refused as a helper, and a differing `atlassian` entry also starts a second `mcp-remote` process and asks for a second sign-in. Check with:

```shell
jq -c '.mcpServers.atlassian // empty' agents/blue-kc*.json | sort | uniq -c
jq -c '.mcpServers.github // empty' agents/blue-kc*.json | sort | uniq -c
jq -c '.mcpServers["aws-knowledge"] // empty' agents/blue-kc*.json | sort | uniq -c
```

Each command should print one line. `tests/agents.sh` runs the same check (see [tests](#tests)). After changing an entry, run `agents/build.sh` and `./install.sh`, start a new chat, and sign in once.

### security scanners

`blue-kc-security` installs missing scanners with `mise use -g`. To install the common ones ahead of time:

```shell
mise use -g gitleaks osv-scanner pipx:semgrep
```

## skills

Skills live in `skills/<name>/SKILL.md` and are installed by `npx skills`, not by `./install.sh`. Current skills:

- `cab`: creating CAB change tickets (moved here from `steering/`, so only agents that load skills see it).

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

[mise](https://mise.jdx.dev) installs the dev tools pinned in `mise.toml` (mdformat, yamlfix, and yamllint):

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

A local pre-commit hook runs it when a commit touches `agents/` or `tests/`. To run it by hand:

```shell
tests/agents.sh
mise run test
```

The repo has tests but no coverage checks.

#### GH PAT

Create a [personal access token](https://github.com/settings/tokens) and add it to `~/.zshenv`:

```shell
echo 'export KIRO_GH_TOKEN=<token>' >> ~/.zshenv
```
