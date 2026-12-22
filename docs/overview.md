# Orchestrator setup overview

A quick overview for demos. Details and reasons are in [agent-design.md](agent-design.md) and [agent-flow.md](agent-flow.md). Agent sources are in `agents/src/`.

## Agents

### Entry agents

| Agent | Job | Can use | Can't use |
| -- | -- | -- | -- |
| `blue-kc-orchestrator` | Main KiroCrew agent. Answers questions, does ops work, runs the pipeline, and writes the Jira and Slack results, including a local credit log line per counted run. | All tools. Every MCP server (Jira, GitHub, Grafana, Jenkins, AWS, Slack, Sumo, ScaleOps, Codecov). It starts the other agents. | Doesn't edit code itself. It sends code work to `blue-kc-dev`. |
| `blue` | Plain Kiro CLI agent for working directly with the user. | Everything. Same servers as the orchestrator. | No deny rules. It doesn't start other agents. |
| `blue-planner` | Plain Kiro CLI planner. Asks questions, then writes a plan. | Read files, web, a read-only shell list, read-only Jira, GitHub, Grafana, Sumo, Jenkins. | Can't write files, run builds or tests, or write to Jira or GitHub. |

### Pipeline agents (code work)

| Agent | Job | Can use | Can't use |
| -- | -- | -- | -- |
| `blue-kc-planner` | Investigates, asks questions, returns a plan. | Read files, code search, web, read-only shell, read GitHub, Jira, Grafana, Sumo, Slack, ScaleOps. | Can't write files, write to Jira, GitHub, or Slack, run kubectl through ScaleOps, or start other agents. |
| `blue-kc-dev` | Builds the plan. Runs the repo's linters and hooks, then commits. | All tools. Jira, GitHub, AWS docs, OpenTofu. | Can't push, open or merge PRs (blocked by deny rules). |
| `blue-kc-reviewer` | Checks the diff against the task and plan. | Read files, a short read-only git list, read Jira and GitHub, CodeRabbit CLI. | Can't write files or write to Jira or GitHub. |
| `blue-kc-security` | Security review with scanners. Runs only on app or infra changes. | Read files, scanners, `mvn org.apache.maven.plugins:maven-dependency-plugin:tree` (run only when the diff touches only `pom.xml` and `src/` files and the pom has no plugin-coordinate, dependency-plugin, extension, module, repository, parent-coordinate, or non-version property changes, otherwise it reads the pom instead, a prompt rule), read GitHub (including code scanning and Dependabot alerts), read Jira, AWS docs. | Can't write files or write to Jira or GitHub. |
| `blue-kc-test` | Runs tests and coverage. | Read files, about 60 fixed test commands. | Can't edit files. No MCP servers, and no linters (dev runs those). |
| `blue-kc-publisher` | Pushes the branch, opens the PR, and does the Jira post-PR steps. | Fixed git and `gh` commands, GitHub PR tools, Jira comment, assign and move. | Can't write files. No other MCP servers. |
| `blue-kc-ci-reviewer` | Reads Jenkins, GitHub checks, Codecov, and CodeRabbit threads. | Read files, read GitHub, Jenkins, Codecov. | No shell, can't write files, can't reply on PRs. |

### Triage and ranking agents (draft only, the orchestrator writes)

| Agent | Job | Can use | Can't use |
| -- | -- | -- | -- |
| `blue-kc-support-triage` | Checks Support tickets against the live requirements. | Read Jira and Confluence. | No shell, no writes, no GitHub. |
| `blue-kc-support-investigator` | Investigates one ticket: code, logs, QA environment. | Read GitHub, Jira, Grafana, Sumo. One `kubectl get` form. | Can't read secrets or pod logs, run `kubectl exec`, or write. |
| `blue-kc-triage-verifier` | Checks every triage draft before any Jira write. | Read Jira, Confluence, GitHub history. | No shell, no writes. |
| `blue-kc-priority` | Ranks open Support tickets into buckets. Builds the release table. | Read Jira, plus one GitHub file-read tool. | No shell, no writes. |
| `blue-kc-sre-investigator` | Investigates one Grafana alert. | Read Grafana, Sumo, Jira, GitHub. | No shell, no AWS, no writes. |

### Scheduled and report agents (read-only)

| Agent | Job | Can use | Can't use |
| -- | -- | -- | -- |
| `blue-kc-flaky-triage` | Weekly flaky test report, one draft ticket per app. | One script command, read GitHub, Jira, Jenkins. | Can't create tickets, branches, or PRs. |
| `blue-kc-renovate-triage` | Finds stale Renovate PRs and groups them by cause. | Read GitHub, Jira, Jenkins. | No shell. Can't edit `renovate.json` or close PRs. |
| `blue-kc-release-review` | Pre- and post-release research and drafts. | Fixed read-only `git`, `kubectl get`, `aws` and `gh api` GET commands, read Jira, GitHub, Grafana, Jenkins, Sumo. | Can only write drafts under `/tmp/BLUE-*/`. Can't post, create tickets, or run `kubectl exec`. |

### Points to make

- Only the orchestrator starts other agents.
- Only the publisher pushes and opens PRs.
- Only the orchestrator writes to Jira (apart from the publisher's post-PR steps) and to Slack.
- Every other agent is read-only or draft-only.

## Steering

Steering files are rules for every agent. `./install.sh` copies them to `~/.kiro/steering`, and each agent loads all of them. They are short on purpose, and each covers one topic.

| File | What it sets | Who it mainly affects |
| -- | -- | -- |
| `steering/blue-jira.md` | BLUE ticket flow: find or create a ticket first, only four work types, the "Product and Feature" field, the post-PR comment, assign and move to In Progress, and the marker lines in triage and alert comments. `BLUE-0` skips all Jira steps. | Orchestrator, publisher, triage agents |
| `steering/git.md` | Branch from `origin/main`. Keep history linear. Rebase unpublished branches. For published branches, add commits or use GitHub's update-branch. Never force-push. | Dev, publisher, all review agents |
| `steering/tests.md` | New and changed lines need 100% coverage. Test quality rules. A mutation check on new tests. A user must approve any line that can't be covered. | Dev, reviewer, test, publisher |
| `steering/coderabbit.md` | Every CodeRabbit thread is fixed or dismissed, and gets a reply on its own thread. The user approves each dismissal. | CI reviewer, dev, orchestrator, publisher |
| `steering/public-repo.md` | Before any commit or PR text, check the repo's "Public Repository Rules" in `AGENTS.md`. | Every agent that commits or writes PR text |
| `steering/ticket-links.md` | Every Jira key in Slack and Jira text is a link to `hbuco.atlassian.net`, but only after a key check. | Orchestrator, SRE and triage flows |
| `steering/english-only.md` | Every reply and interaction is in English. | Every agent |
| `steering/github-rate-limits.md` | GitHub primary and secondary limits: check `gh api rate_limit` once, batch reads, send writes serially, retry on 403 or 429 at most 3 times, then report a partial result. | Every agent |

## Skills

Skills are procedures an agent loads only when the task needs them. `npx skills` installs them into `~/.agents/skills`. Agents read them from there, so a change reaches agents only after merge and `npx skills update`.

### In this repo

| Skill | What it does | Used by |
| -- | -- | -- |
| `blue-support-triage` | Triage of Support tickets, QA regressions, and developer customer Bugs. Checks the requirements pages, proposes links, and drafts a marker comment and a Bug. Read-only. Has an anonymized config. | `blue-kc-support-triage`, `blue-kc-support-investigator`, `blue-kc-triage-verifier` |
| `blue-priority` | Ranks open Support tickets into eight buckets. Builds the release table that says if an issue is new. | `blue-kc-priority`, `blue-kc-triage-verifier`, `blue-kc-support-investigator` (release table reference only) |
| `flaky-tests` | Reads Codecov test analytics through a small script. Finds flaky and always-failing tests. Drafts one ticket per app. | `blue-kc-flaky-triage` |
| `cab` | How to create and edit CAB change tickets: change type, link to a BLUE ticket, field limits. | Any agent on a CAB task |

### Installed separately (not in this repo)

| Skill | What it does | Used by |
| -- | -- | -- |
| `renovate-pr-triage` | Finds stale Renovate PRs, reads Jenkins failures, groups by cause. | `blue-kc-renovate-triage` |
| `pre-release-review` and `post-release-review` | Release review checklists. They live in the workspace repo. | `blue-kc-release-review` |
| `sumo` | Sumo Logic index and source mappings per service. | `blue-kc-sre-investigator`, `blue-kc-support-investigator` |

## Steering versus skills

|  | Steering | Skills |
| -- | -- | -- |
| Loaded | Always, by every agent | Only when the task matches |
| Holds | Rules that apply everywhere | Step-by-step procedures for one job |
| Install | `./install.sh` | `npx skills add` and `npx skills update` |
| Folder | `~/.kiro/steering` | `~/.agents/skills` |
