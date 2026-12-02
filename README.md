# brad-agentic-files

Agentic configuration for brad

## agent setup

### steering install

```shell
./install.sh
```

This symlinks every `steering/*.md` file into `~/.kiro/steering` (and every `agents/*.json` file into `~/.kiro/agents`, see [agents](#agents)), so edits in this repo apply the next time the agent starts. Re-run it after adding or renaming steering files; it also removes links to files that no longer exist. An existing file in `~/.kiro/steering` that differs from the repo copy is backed up to `<name>.bak` before it is replaced.

> [!NOTE]
> `kiro-cli chat --v3` skips symlinked steering files ([kirodotdev/Kiro#9787](https://github.com/kirodotdev/Kiro/issues/9787)). The default v2 engine loads them.

## agents

`./install.sh` also symlinks every `agents/*.json` file into `~/.kiro/agents`, with the same backup and stale-link handling as steering files.

| Agent | Role |
| -- | -- |
| `blue` | Implements, commits, pushes, and opens PRs |
| `blue-planner` | Plans with the user, then runs the pipeline below with the `subagent` tool. Never writes files or performs remote writes itself |
| `blue-reviewer` | Read-only check of the branch diff against the ticket and plan |
| `blue-security` | Read-only security review of the diff, with scanners |
| `blue-test` | Runs the repo's tests, linters, and coverage checks without editing files |
| `blue-ci-reviewer` | Reads GitHub checks, Jenkins builds, and Codecov coverage for the PR |

### pipeline

After you approve a plan, `blue-planner` runs one subagent call per step and reads each stage's verdict line before the next call:

1. `blue` implements the plan on the ticket branch and commits.
2. `blue-reviewer` and `blue-security` run in parallel. `NEEDS_CHANGES` or `SECURITY_FINDINGS` goes back to step 1.
3. `blue-test` runs the checks. `TESTS_FAIL` goes back to step 1.
4. `blue` pushes and opens a full PR. It opens a draft only when you ask for one.
5. `blue-ci-reviewer` reads CI results, and is skipped for draft PRs. `CI_PASS` is done, `CI_PENDING` reports and stops, and `CI_FAIL` goes back to step 1, then 2 and 3, a push to the same PR, and 5.

Fix loops stop after 3 rounds and ask you how to proceed.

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
