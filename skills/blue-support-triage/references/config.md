# Triage config

[config/blue-triage.json](../config/blue-triage.json) holds every ID, group, person, and limit that the `blue-support-triage` and `blue-priority` skills use. It is public, so it is anonymized (see below). A change reaches the agents only after it merges and the user runs `npx skills update`.

## Schema version 2

| Key | Type | Used for |
| -- | -- | -- |
| `schema_version` | integer, `2` | Reject a config of another version |
| `lookback_days` | integer, 1 to 366 | Link search window, and the release table cutoff |
| `window` | integer, `2` | How many newest releases count as new |
| `pages.requirements` | numeric string | Confluence requirements page, read live by ID |
| `pages.extracts` | numeric string | Confluence extracts page, read live by ID |
| `release_notes.folder_ids` | numeric strings | Confluence release notes folders, one per year, searched with `ancestor = <id>` |
| `release_management.repo`, `.ref` | `<owner>/<repo>`, `main` | Repo and ref that hold the deploy lists |
| `release_management.deploy_list_dir` | relative path | Folder of the deploy list files |
| `release_management.deploy_list_file_pattern` | regex | Deploy list file name, group 1 is the release version |
| `branch_pattern` | regex | Release branch name, group 1 is the version, group 2 a hotfix suffix |
| `groups.blue`, `.qa`, `.dev` | Jira group names | Which tickets are team-reported and skip the required-items and extracts checks (`groups.blue`), QA regressions, the developer bucket, and the developer customer Bug list |
| `people[]` | `alias`, `role`, `account_id` | Matches a reporter's account ID to a lead or product team member. Reporter precedence: a role of `lead` or `product` wins over `groups.qa`, which wins over `groups.dev` |
| `customer_classes[]` | `id`, `rank`, `criteria[]` | Classes a customer is matched to, and whether a single one is a priority |
| `multi_customer_signals` | `state_field`, `labels[]` | Field and labels that mean several customers |
| `product_repos` | option ID to repo list | Repos per Product and Feature option, empty when unknown. Every list is empty today, so the cause search for a Bug with no components can use only its text and links. Filling `product_repos` improves the `new` value for those Bugs |
| `regression_env` | `context`, `namespaces[]`, `flux_repo`, `tf_repo`, `config_repo` | The nonprod QA environment checked for an `ENVIRONMENT_ISSUE` |
| `priority.exclude_summary_prefixes` | non-empty strings | Summary prefixes of the release review Support tickets that the triage candidates and the priority queue leave out. Generic review names only, never a person, customer, or ticket-specific text |
| `priority.jira_writes` | `off`, `dry-run`, or `on` | Whether the orchestrator sets the Jira priority of verified bucket 1 to 3 rows (see Jira Priority in the `blue-priority` skill). `off` writes nothing, `dry-run` plans and makes no Jira call, `on` writes |
| `priority.max_jira_writes` | integer from 1 to 20 | Cap on the keys the orchestrator handles in step 7b of one run |
| `priority.jira_undefined` | `id`, `jira_name` | The Jira priority that means no priority is set. The queue may overwrite it |
| `priority.jira_priority` | keys `"1"` to `"8"` (bucket numbers) | Per bucket, `{id, jira_name}` of the priority to set, or `null` for no write. Buckets 4 to 8 are `null`. Bucket 3 needs `"when_new": "no"`. IDs are numeric strings, distinct from each other and from `jira_undefined.id` |
| `limits.max_tickets`, `.max_investigations` | integers | Per-run caps |

Switching `priority.jira_writes` to `on` is a config PR: merge it, then run `npx skills update`. The agents read the installed copy, so nothing changes before that.

What each use matches on:

- People match on the reporter's `account_id` only, never on a display name.
- The triage candidate query names no group: it is the team's Support dashboard JQL plus `assignee is EMPTY` (written out in the skill). A ticket is team-reported when the same JQL with `AND reporter in membersOf("<groups.blue>")` returns its key; every other ticket is non-team. Only non-team tickets get the required-items and extracts checks. The QA and developer groups match through JQL `membersOf("<group>")` the same way.
- Products match on the option ID of `customfield_10311`. The five IDs are the ones in `steering/blue-jira.md`.
- Releases match on the version that `deploy_list_file_pattern` or `branch_pattern` captures.
- Customer classes match on the criteria text, which describes a kind of organization.
- Excluded release review tickets match when the Support ticket's summary starts with one of `priority.exclude_summary_prefixes`, compared on the returned summary text. Both the triage candidates and the priority queue leave them out.

## Anonymized

- IDs and UUIDs are never changed: page IDs, folder IDs, field and option IDs, label IDs, and account IDs stay exactly as Jira and Confluence hold them.
- Names, emails, initials, and job titles of people are never stored. Neither are customer, state, or partner names, hostnames, or AWS account numbers.
- A person is stored as an alias `<Role> <Letter>`. The roles are `Lead`, `Product Member`, `QA Member`, and `Developer` (`role` values `lead`, `product`, `qa`, `dev`). Each alias is unique, and the letters are assigned in entry order, never from a person's name or initials.
- An example email uses only `@example.invalid`.
- The mapping from an alias to a person is never stored: not in the file, a comment, a commit message, a test, or PR text.
- A customer class describes a kind of organization that can hold several organizations, never one named or uniquely described entity.
- No key is named `name`, `display_name`, `email`, `title`, `customer`, or `state`.

`tests/agents.sh` checks the shape and the schema of this file.

## Yearly step

Each December, add the next year's release notes folder ID to `release_notes.folder_ids`. Until it is there, a release in that year takes its PROD date from the Jira version `releaseDate`, and the report warns that the folder is missing.
