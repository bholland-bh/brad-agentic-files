# Tests and Coverage

These rules override the "Ask before writing tests" rule in the agent steering. In repos with coverage checks, write tests for every code change without asking.

## Coverage Requirement

- New and changed lines in the diff must have 100% line and branch coverage, except lines the user approves per "Uncoverable Code".
- Overall project coverage must not drop. A drop caused only by lines the user approved per "Uncoverable Code" doesn't count.
- Exclusions are documented in each repo's `README.md` or `AGENTS.md`. Follow them, and don't add new exclusions or inline coverage-ignore comments without asking. "Uncoverable Code" below is the one exemption, and only the user can approve it.

## Writing Tests

- Follow the project's existing test framework, layout, and naming.
- When behavior can't be exercised directly, mock the dependency and assert on what your code returns or the arguments it passes. A test that only checks what a mock was told to return tests the mock, not the code.
- Use synthetic data only. Never use real PHI or PII in fixtures.

## Test Quality

These rules apply in every repo, with or without coverage checks. Coverage shows which lines ran, not whether a test would notice a bug. Every new or changed test must fail when the behavior it covers breaks.

- Assert on a result or a side effect. A test with no assertion, or one that only checks that no error was raised, doesn't count, unless not raising is the behavior.
- Use literal expected values. Don't compute them with the code under test or a copy of its logic.
- Mock only boundaries such as the network, the clock, and other services.
- Don't write a test only to reach a line or branch. If a line can't be tested in a way that checks its behavior, leave it uncovered and propose it under "Uncoverable lines" (see Uncoverable Code).
- Don't delete, skip, or weaken an existing test or assertion unless the plan changes that behavior. Report each one and why.
- Check that the test runner and CI pick up each new test (file name, location, and any CI test list).
- Plans name the behavior each new test checks and its expected result.

## Mutation Check

The agent that writes the tests proves they work before it finishes. A mutant is a small deliberate break in the changed code. A test kills it by failing. A mutant that every test passes on has survived.

1. Commit your work first, so the tracked tree is clean: `git status --porcelain --untracked-files=no` prints nothing. Leave untracked files alone and never delete them to make it print nothing.
2. If the repo already configures a mutation testing tool (see its AGENTS.md, README, build files, or CI), run it on the changed files only. Otherwise make the breaks by hand. Make a step 5 mutant by hand if the tool can't reach it.
3. Make one mutant per changed behavior, at most 5 that count toward the cap per round: negate a condition, move a boundary by one, return a different value, or remove a call that has a side effect. Choose mutants first for the behaviors the plan names, and prefer tests that no other mutant already checks. Each mutant must change a line this change added or edited (step 5 has the one exception), and must still compile and load. The first 5 mutants closed in a round as "doesn't change behavior" don't count toward the 5. The 6th and later closed mutants count toward the cap, so a round makes at most 10 mutants and `not checked (cap)` stays reachable. A syntax error or a load failure is not a mutant. The cap limits how many mutants you make, not how many tests you keep. A new or changed test may be listed as `not checked (cap)` only when the round made 5 mutants that count toward the cap, and is never deleted for that reason.
4. For each mutant, run only the tests that cover it and note every test that failed and its message. Then run `git restore <file>` and confirm `git status --porcelain --untracked-files=no` prints nothing. Never commit a mutant. Never delete untracked files to make the command print nothing.
5. Every new or changed test either kills at least one mutant or is listed as `not checked (cap)` or `not checked (no mutable code)`. A mutant closed as "doesn't change behavior" is not a check of any test, so make another mutant for each test left with no kill. A new or changed test that no mutant on a changed line can break (for example a test of untouched code next to the change, or any test in a tests-only change) is checked with a mutant on the code that test covers instead, even if that code is unchanged. That mutant counts toward the 5. A log call or a message string is mutable (remove the call, return a different string), so a test of one gets a mutant like any other. List a test as `not checked (no mutable code)` only when it covers no code at all (for example a test of a config or data file with no executable code), with a reason that names why no mutant can break it. The reviewer judges the reason and also checks that test against Test Quality. Never delete a test for that reason. Fix or delete a new or changed test only when a mutant that changes its behavior was made and the test still passed. For a survivor, add or fix a test and commit the test fix first. Then apply the same mutant again, rerun the tests, record the final result (the failing tests and message) in the table, and run `git restore <file>`. Confirm `git status --porcelain --untracked-files=no` prints nothing. A survivor is closed only when the rerun fails, or the table states why the mutant doesn't change behavior. The reviewer judges that reason.
6. Report a table: file:line, the break, every test that failed and its message, or `survived` with the reason. Add one `not checked (cap)` row for each new or changed test the cap left out, and one `not checked (no mutable code)` row with its reason for each test that has no mutable code.

When the change adds or edits no tests, report `Mutation check: not applicable (no tests changed)`. In a fix round, check only the tests added or changed in that round.

## Verify Before Opening a PR

- Run the project's test and coverage task locally before opening a PR.
- In the PR description, cite the line and branch coverage for the changed code.
- In the PR description, give the mutation check result: mutants that count toward the cap, mutants closed as not changing behavior (the first 5 don't count toward the cap), mutants killed, each survivor with its reason, and the number of tests listed `not checked (cap)` and `not checked (no mutable code)`.
- Treat every PR as a full PR unless the user asks for a draft. Draft PRs skip the coverage checks.

## Uncoverable Code

An uncovered changed line blocks until the user approves it. If a line or branch can't be covered, the agent that writes the tests proposes it in its "Uncoverable lines" report, for the whole branch diff in every round. An entry is `file:line`, the line's code text (trimmed and copied exactly, and short: its first 80 characters when the line is longer), and the reason no test can cover it. "Hard", "slow", or "no time" is not a reason. The line stays blocking until the user approves it, and silence is never approval. Approval attaches to the file, the code text, and the reason. The line number is only a hint, because a branch update can move a line without touching it. A stage that checks an approved entry finds its line by file and code text: the line of that file whose trimmed text equals the code text (or starts with it, when it was cut), and when several lines match, the one nearest the number. A shifted number still matches, and the stage reports the entry as matched. An approved entry whose code text no longer exists in that file is reported as stale: it exempts nothing, and any missed line it no longer covers fails as usual. A new code text or reason makes a new or changed entry, which needs the user's approval again. A change to only the line number is not a change. Only lines approved by the user are left out of the 100% changed-line requirement, the project coverage rule, and any coverage threshold, in the test stage and the CI review, and every other uncovered changed line still fails them. A coverage check that fails only because of approved lines is reported but doesn't fail their verdict, and it stays red on the PR. The reviewer only advises, and the user approves. An agent with no pipeline (such as a plain Kiro CLI agent that has no `blue-kc-orchestrator`) asks the user itself before it finishes. The PR description lists each approved entry with its code text and reason and says it was approved by the user, which explains the red check.

## Repos Without Coverage Checks

The coverage requirement applies only to repos that already have coverage checks configured. Some repos, such as Terraform/OpenTofu, don't. In those repos, tell the user there are no coverage checks instead of skipping the requirement without saying so.
