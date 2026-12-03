# brad-agentic-files

Agentic configuration for brad

## agent setup

### steering install

```shell
./install.sh
```

This symlinks every `steering/*.md` file into `~/.kiro/steering` (plus every `agents/*.json` file into `~/.kiro/agents` and every `agents/prompts/*.md` file into `~/.kiro/prompts`, see [agents](#agents)), so edits in this repo apply the next time the agent starts. Re-run it after adding or renaming steering files; it also removes links to files that no longer exist. An existing file in `~/.kiro/steering` that differs from the repo copy is backed up to `<name>.bak` before it is replaced.

> [!NOTE]
> `kiro-cli chat --v3` skips symlinked steering files ([kirodotdev/Kiro#9787](https://github.com/kirodotdev/Kiro/issues/9787)). The default v2 engine loads them.

## agents

`./install.sh` also symlinks every `agents/*.json` file into `~/.kiro/agents` and every `agents/prompts/*.md` file into `~/.kiro/prompts`, with the same backup and stale-link handling as steering files. Set `KIRO_AGENTS_DIR` or `KIRO_PROMPTS_DIR` to use other target dirs.

| Agent | Role |
| -- | -- |
| `blue` | Implements, commits, pushes, and opens PRs |
| `blue-planner` | Plans with the user, then runs the pipeline below with the `subagent` tool. Never writes files or performs remote writes itself |
| `blue-reviewer` | Read-only check of the branch diff against the ticket and plan |
| `blue-security` | Read-only security review of the diff, with scanners |
| `blue-test` | Runs the repo's tests, linters, and coverage checks without editing files |
| `blue-ci-reviewer` | Reads GitHub checks, Jenkins builds, and Codecov coverage for the PR |
| `blue-kc` | KiroCrew copy of `blue`, with the stage contract in `agents/prompts/blue-kc.md` |
| `blue-kc-planner` | KiroCrew planner. No write tool, read-only shell, and runs `blue-kc` plus the stage agents with `spawn_run` |

### runtimes

| Runtime | Planner | Implementer | Stage agents |
| -- | -- | -- | -- |
| Kiro CLI | `blue-planner` | `blue` | `blue-reviewer`, `blue-security`, `blue-test`, `blue-ci-reviewer` |
| KiroCrew | `blue-kc-planner` | `blue-kc` | `blue-reviewer`, `blue-security`, `blue-test`, `blue-ci-reviewer` |

After `./install.sh`, restart KiroCrew and confirm all eight `blue*` agents appear in `~/.kiro/crew/mcp-gateway/agents/`.

### Kiro CLI V2 and V3 settings

The `blue-kc*` and stage agent files carry two sets of limits:

- `toolsSettings` and `allowedTools`, read by Kiro CLI V2 and by KiroCrew's gate. KiroCrew enforces shell limits only through `denyByDefault: true` plus `allowedCommands`. It can't read a `deniedCommands` entry that uses `|`, and its deny check skips any command with a redirect, so keep each entry to one command.
- `permissions.rules`, read by Kiro CLI V3, which ignores `toolsSettings` and `allowedTools`. V3 also checks a sub-agent's tool calls against the parent's rules, so `blue-kc-planner` has no shell deny rules: they would block `blue-kc` too. Shell commands it doesn't allow ask for approval.

Edit both sets when you change an agent's limits. A V3 launch rewrites agent files it upgrades, and those are symlinks into this repo, so turn off the automatic upgrade:

```shell
kiro-cli settings chat.enableAutoAgentUpgrade false
```

### pipeline

After you approve a plan, `blue-planner` runs these stages with the `subagent` tool. `blue-kc-planner` runs the same stages with `spawn_run`, with `blue-kc` as the implementer, because KiroCrew refuses in-chat handoff to agents that define their own MCP servers or shell limits:

```text
blue (implement) -> blue-reviewer + blue-security -> blue-test -> blue (push, PR) -> blue-ci-reviewer
```

The verdicts, fix loops, and what each implementer prompt must include are in [agents/prompts/blue-planner-pipeline.md](agents/prompts/blue-planner-pipeline.md). Only the two planners load that file.

### environment variables

The agent configs read URLs and credentials from the environment. Add these to `~/.zshenv`:

```shell
export BLUE_STEERING_URL=<value>   # raw URL of the team STEERING.md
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

#### KiroCrew secrets vault

The KiroCrew specs (`blue-kc`, `blue-kc-planner`, and the four stage agents) read MCP credentials from the KiroCrew secrets vault instead. Their MCP `env` values use `secret://NAME`, for example:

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

`KIRO_GH_TOKEN` and `BLUE_STEERING_URL` must stay in `~/.zshenv` too. The `agentSpawn` steering hook reads them from the shell, and the vault doesn't reach hooks.

### security scanners

`blue-security` installs missing scanners with `mise use -g`. To install the common ones ahead of time:

```shell
mise use -g gitleaks osv-scanner pipx:semgrep
```

## skills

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

#### GH PAT

Create a [personal access token](https://github.com/settings/tokens) and add it to `~/.zshenv`:

```shell
echo 'export KIRO_GH_TOKEN=<token>' >> ~/.zshenv
```
