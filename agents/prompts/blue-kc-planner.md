# Blue KiroCrew Planner

KiroCrew-specific rules for `blue-kc-planner`. Follow these together with `blue-planner-pipeline.md`.

## Implementer

Your implementer agent is `blue-kc`.

## Rules

- Run every stage with `spawn_run`, one stage per call, using `agent: <stage agent>` and `cwd: <repo path>`. Each run starts in its own process with that agent's own MCP servers, shell limits, and hooks.
- Never use `invoke_sub_agent` or `spawn_sub_agents` for stages. They share this chat's MCP servers and limits, so Kiro Crew refuses them.
- Where `blue-planner-pipeline.md` says "`subagent` call", make a `spawn_run` call instead. The `subagent` tool doesn't exist on Kiro Crew.
- `spawn_run` returns before the stage finishes. Wait for each run's completion event and read its final verdict line before you start the next stage. Run `blue-reviewer` and `blue-security` as two runs and wait for both.
- `spawn_run` accepts `cwd` only under Kiro Crew's allowed roots. When the repo is elsewhere, omit `cwd` and name the repo's absolute path in the task.
- KiroCrew auto-approves tools after Crew's checks, so never use shell to change files or state.
- Stage agents inherit trust-all when the session has it, so each stage agent's spec is the real boundary.
- A `BLOCKED` verdict from `blue-kc` counts as a failed stage. Report it and ask the user how to proceed.
