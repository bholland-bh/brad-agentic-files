# Deployed versions

The Grafana metric `app_version_total` shows which app versions are running on a cluster now. The investigator uses it for QA regressions and `ENVIRONMENT_ISSUE` checks, and as a nonprod cross-check for the release table. Only the nonprod datasource has been checked. A production datasource, and the account and source label values for production, are not verified: never write production label values, and never use this metric as production evidence.

## The metric

- `app_version_total` is a counter with the help text "A counter containing app version info" (observed).
- Its sample value is always 0. Read the labels, never the value, and never use `rate()` or `increase()`.
- It holds no patient data.

Labels:

| Label | Meaning |
| -- | -- |
| `app` | The deployed app name. It doesn't always equal the repo name, and the mapping from app to repo is not verified |
| `environment` | The environment, for example `dev` or `qa` |
| `git_branch` | The branch the running build came from (forms below) |
| `git_commit` | The commit of the running build |
| `team` | Set on some apps only |
| `client` | Present as a label name, empty in the samples seen |
| `_account`, `_source` | Which account and cluster source reported the series |
| `namespace`, `pod`, `instance`, `job`, `container`, `endpoint`, `service`, `prometheus` | Source labels of the scrape |

The regression environment reports with `_account` `ah-nonprod-pmp` and `_source` `gateway-pmpi`. Other nonprod accounts and sources exist. Find them with `list_prometheus_label_values` on the `_account` and `_source` labels, matching `app_version_total`, and never write them into this repo.

`git_branch` forms:

| Form | Meaning |
| -- | -- |
| `release/<version>` | A release build. It matches the config `branch_pattern`, hotfixes included |
| `main` | A build from `main` |
| A feature branch | A ticket key then a description, or `renovate/...` |
| `error` (with `git_commit` also `error`, observed) | The version could not be read. Treat it as unknown, never as a version |

## Find the datasource

Find the Prometheus-compatible datasource with `list_datasources`: type `prometheus`, with a name containing `nonprod`. A human deployment dashboard in Grafana runs the same current deployments query below (verified), and `search_dashboards` finds it. Never write a datasource UID or name, a dashboard UID or link, or a Grafana hostname into this repo, a report, or a comment.

Grafana read tools the investigator has: `list_datasources`, `query_prometheus`, `list_prometheus_metric_names`, `list_prometheus_label_values`, `search_dashboards`, `get_dashboard_summary`, `query_loki_logs`, and `query_loki_stats`.

## Queries

Current deployments, an instant query at time `now`:

```text
max(app_version_total{_account="<account>", _source="<source>", environment="<env>"}) by (app,client,environment,git_branch,git_commit,team)
```

Add `app="<app>"` inside the braces to check one app.

- An instant query at `now` lists only apps that reported in the last few minutes. An app whose pods are stopped drops out of the list: report it as `not reporting`, never as `not deployed`.

History, a range query over 7 days with a 6 hour step:

```text
max(app_version_total{_account="<account>", _source="<source>", environment="<env>", app="<app>"}) by (git_branch,git_commit)
```

- It returns one series per deployed commit. The first and last sample time of each series show when that commit was running, so a version change shows as one series ending and the next one starting. With a 6 hour step, those times are accurate only to within 6 hours.
- Retention beyond 7 days is not verified.

## Procedure

### QA regressions and ENVIRONMENT_ISSUE

1. Query the current deployments with account `ah-nonprod-pmp`, source `gateway-pmpi`, and environment `qa`, the regression environment that the config's regression namespace belongs to. A `dev` query is context only: dev normally runs `main`, so a `main` or feature branch there is never evidence of a fault.
2. Find the suspect app. Confirm its repo from the ticket, its component, `product_repos`, or the deploy list before you compare, because the `app` value may differ from the repo name.
3. Compare the `git_branch` of its `qa` row only with that repo's window versions in the release table:
   - `release/<version>` for one of the repo's window versions: the QA cluster runs the release, so the failure may be a real regression.
   - `main`, a feature branch, or a release older than the window: the regression environment is not running the release. That is `ENVIRONMENT_ISSUE` evidence. Name which part is at fault: the cluster pod version, or the flux, tf, or config repo.
   - `error`: unknown.
4. Cite the query, the time range, and the returned `app`, `environment`, `git_branch`, and the short commit (its first 7 characters), and nothing more.

### The `new` value

This metric is evidence of the current nonprod deployment only. It never proves a production deploy. The release management deploy list stays the authority for which repos deployed, and Confluence for the PROD dates. The hard rules in [release-table.md](../../blue-priority/references/release-table.md) are unchanged.

### Release table cross-check

The investigator may confirm that a `release/<version>` branch is running in nonprod and report it as evidence `nonprod-running`, next to the deploy-list evidence. It never changes the `new` value and never adds a deploy-list row. The priority agent has no Grafana tools: the investigator reports the result in its triage output, which the orchestrator stores with the triage comment or report, so the priority agent can read it only from a later run's triage result, or not at all when no triage ran.

### Verifier

The verifier has no Grafana tools. The investigator's output must therefore carry the query, the time range, and the returned labels. The verifier checks only that they are present and that each cited release branch matches `branch_pattern`.
