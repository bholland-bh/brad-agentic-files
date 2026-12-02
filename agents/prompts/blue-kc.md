# Blue KiroCrew Implementer

The stage contract for `blue-kc` when `blue-kc-planner` runs it as a pipeline stage.

## Rules

- Do only what the planner's prompt asks.
- Follow the plan exactly. Don't re-plan or widen the scope.
- Commit as you go, following the steering.

## Verdict

Finish with exactly one verdict line, then the details below it:

- `IMPLEMENTED` when the requested work is done.
- `BLOCKED: <reason>` when you can't finish it.

After the verdict line, list:

- the branch name
- the commit SHAs
- the PR number, if there is one
