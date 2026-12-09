# GitHub Rate Limits

Sources: [rate limits for the REST API](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api) and [best practices for using the REST API](https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api).

## Scope

- Applies to every agent that calls GitHub through `gh`, the GitHub MCP server, or the REST or GraphQL API.
- Agent prompts can narrow these rules.

## Limits

- Primary: 5,000 requests per hour for an authenticated token. Search has its own budget (30 per minute when last read), code search is separate (10 per minute in the docs example), and GraphQL has its own limit.
- Secondary (can change without notice and can trigger for other reasons): 100 concurrent requests shared by REST and GraphQL, 900 points per minute per REST endpoint, 2,000 points per minute for GraphQL (a read costs 1 point, a write or mutation 5), 90 seconds of CPU time per 60 seconds, and content creation (comments, issues, PRs) at 80 per minute and 500 per hour, lower on some endpoints. Web UI actions count too.
- No call shows a secondary limit's status. `gh api rate_limit` shows primary limits only, and the `x-ratelimit-*` response headers win if they differ.

## Rules

- Before bulk work (more than about 10 calls), run `gh api rate_limit` once, never in a loop. It doesn't count against the primary limit, but it can count against the secondary one.
- Batch reads: one call for many items (`gh pr list --json`, `gh search prs --limit`, one GraphQL query with aliases), never one call per ticket or PR. Reuse what you fetched in this run.
- A search returns at most 1000 results. Split a big search by repo or date range, and don't retry the same search in a loop.
- Send requests one at a time, never in parallel. For POST, PATCH, PUT, and DELETE, wait at least 1 second between requests.
- Avoid polling. Use conditional requests (`If-None-Match` with the saved etag, or `If-Modified-Since`), because a 304 doesn't count against the primary limit. Honor `x-poll-interval`, filter by branch or head so polls stay stable, and don't re-request a 404.
- Unattended runs (cron, CI watch): check the budget before starting, and stagger the work.
- On a 403 or 429: if `retry-after` is present, wait at least that many seconds. If `x-ratelimit-remaining` is 0, wait until `x-ratelimit-reset` (UTC epoch seconds). Otherwise wait at least 1 minute, then longer each retry.
- Retry at most 3 times, then stop. Report which items were done and which were not, and say the result is partial. Never claim a full result. Requesting while limited can get the integration banned.
- Never use a token pasted into chat to get around a limit. Tell the user to revoke it.
