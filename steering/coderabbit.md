# CodeRabbit Review Comments

Every CodeRabbit review comment on a PR must be addressed or dismissed, and each one gets a reply on its own thread. Only `blue-kc` starts the agents involved. Each agent does its own part and nothing else.

## Who Does What

| Agent | Part |
| -- | -- |
| `blue-kc-ci-reviewer` | Finds the open CodeRabbit threads (unresolved, with no `Addressed in ` or `Dismissed: ` reply) and reports them. It never replies |
| `blue-kc-dev` | Fixes each thread, or decides to dismiss it, and reports one row per thread. It never replies on GitHub |
| `blue-kc` | Shows the user every dismissal and waits for approval, then gives the publisher the approved table |
| `blue-kc-publisher` | Pushes the fix commits, then replies on each thread in the table |

## Find the Threads

- Read the PR's review threads with `@github/pull_request_read`, method `get_review_comments`. It shows which threads are resolved.
- A CodeRabbit thread is one whose first comment has the author login `coderabbitai[bot]`.
- A CodeRabbit thread is OPEN only when it is unresolved and has no later reply, by any author, whose body starts with `Addressed in ` or `Dismissed: `. Any OPEN thread makes the CI verdict `CI_FAIL`, even when every check is green.
- List unresolved threads that have such a reply separately, as `Replied, still unresolved`. They are for information only and don't affect the verdict.
- List each OPEN thread: the comment ID, `file:line`, what it asks for, and its URL. The comment ID is the number in the `#discussion_r<id>` anchor, not the GraphQL `PRRT_` node ID.

## Fix or Dismiss

For each thread, `blue-kc-dev` either changes the code or dismisses the comment with a one-line reason. Valid reasons are that the comment is wrong, out of scope, already covered, or conflicts with a repo or steering rule. Report one row per thread:

| Comment ID | Status | Reason |
| -- | -- | -- |
| `<id>` | `ADDRESSED` | What changed, and the commit |
| `<id>` | `DISMISSED` | The one-line reason |

## User Approves Dismissals

`blue-kc` shows every `DISMISSED` row to the user and waits for approval before the publisher replies to it. A dismissal the user rejects goes back to `blue-kc-dev` as a fix.

## Reply

- Reply only after the push succeeds. Never reply before it.
- Reply on the thread itself, to the comment ID, never as a general PR comment.
- Reply only to the comment IDs in the table `blue-kc` gives the publisher.
- `ADDRESSED`: `Addressed in <short sha>: <what changed>`
- `DISMISSED`: `Dismissed: <reason>`
- Don't resolve threads. Leave resolving to CodeRabbit or the user.
- Keep the reply bodies exactly as above. The CI reviewer decides whether a thread is OPEN by the `Addressed in ` and `Dismissed: ` prefixes.
- If a reply can't be posted, report the thread and end with `BLOCKED`.
- Replies are not a new fix round. The 3-round fix cap counts only rounds that go back to `blue-kc-dev`.

## Keep Public Text Clean

Replies are public text. Put only the change, the commit, and the reason in them. Follow the public-repo check in the repo's `AGENTS.md`, if it has one.
