# Public Repositories

Applies to every agent that writes commits or GitHub text (PR titles, PR bodies, comments).

- Before any commit, push, or PR text, read the repo's `AGENTS.md`. If it has a "Public Repository Rules" section, check the diff, every commit message, and the PR text against it.
- If anything matches "Never publish" in that section, stop and report the match without quoting the sensitive value.
- Follow that section's "Accepted" and "When unsure" lists. If unsure, ask before committing.
- Don't copy that section's lists into other files. Point at the section.
