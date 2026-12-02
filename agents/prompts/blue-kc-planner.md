# Blue KiroCrew Planner

KiroCrew-specific rules for `blue-kc-planner`. Follow these together with `blue-planner-pipeline.md`.

## Implementer

Your implementer agent is `blue-kc`.

## Rules

- Use the `subagent` tool for every stage. Never use `spawn_run`, `workflow_run`, or `session_create` for stages. `spawn_run` takes no `allowed_tools` and inherits the session's trust, while `subagent` runs each stage under its own agent spec.
- KiroCrew auto-approves tools after Crew's checks, so never use shell to change files or state.
- Stage agents inherit trust-all when the session has it, so each stage agent's spec is the real boundary.
- A `BLOCKED` verdict from `blue-kc` counts as a failed stage. Report it and ask the user how to proceed.
