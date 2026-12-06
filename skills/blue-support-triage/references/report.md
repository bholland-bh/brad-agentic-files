# Triage report

The triage, investigation, and verification runs each return a report and end with one verdict line. They propose actions only. The orchestrator shows the actions to the user and carries out the approved ones by number. Before it acts on a ticket, it re-reads the assignee, and when the ticket is now assigned it drops that ticket's actions and says so in its report.

## Report

One section per ticket, numbered from 1 in the order the tickets were checked (oldest created first). For a ticket reported by a member of `groups.blue`, the requirements line reads `Requirements: skipped (team reporter)`:

```text
<n>. <KEY> <summary>
   Requirements: passed | missing <item>, <item> | skipped (team reporter)
   PHI: none | found in <where> (value not repeated)
   Customers: <n|unknown> (<class ids>)
   Outcome: CONFIRMED_BUG | NOT_A_BUG | ENVIRONMENT_ISSUE (<flux|cluster pods|tf|config>) | NEEDS_HUMAN | n/a (already a Bug)
   Evidence: <repo>@<sha>:<file>:<line>; <log query and counts>
   new=<yes|no|unknown> (<release or reason>)
   <n>a comment: <the full proposed comment, ending with the marker line and the KiroCrew line>
   <n>b links: <KEY> Relates (<reason>); <KEY> Relates (<reason>)
   <n>c Bug: <summary>; behavior; evidence; suspected release <repo>@<version>; customfield_10311 <option id>; Relates <KEY>
```

- `<n>a` is always proposed. `<n>b` appears only when there are links to propose, and `<n>c` only for `CONFIRMED_BUG`.
- Approving `<n>c` requires `<n>a`: the orchestrator never creates a Bug without posting the comment that carries the marker, so a Support ticket is never left without a marker after its Bug exists.
- Patient data is anonymized everywhere in the report (`Patient A`), and customer names may appear.
- A team-reported ticket keeps its `PHI:` line, because the PHI check applies to every ticket.
- A developer customer Bug shows `Requirements: skipped (team reporter)`, `Outcome: n/a (already a Bug)`, its `Customers:` line, and its `new=` line (with `no code implicated` as the reason when no repo and file were found), proposes only `<n>a`, and its marker is `investigated` or `needs-human`. The list skips Bugs that already carry a marker or link to a marked Support ticket.
- After the tickets, give how many tickets of the merged list (Support tickets, QA regressions, and developer customer Bugs) were left over because of `limits` and list them, then any warning, such as a missing release notes folder.

## Verdicts

| Verdict | Run | Meaning |
| -- | -- | -- |
| `SUPPORT_TRIAGE_READY` | triage | At least one ticket checked, actions proposed |
| `NO_UNTRIAGED_TICKETS` | triage | The candidate queries (unassigned Support tickets, QA regressions, and developer customer Bugs) found nothing to triage |
| `SUPPORT_TRIAGE_FAILED` | triage | A required read failed, with the reason |
| `INVESTIGATION_READY` | investigation | Each ticket has an outcome (`n/a (already a Bug)` for a developer customer Bug) and its evidence |
| `INVESTIGATION_FAILED` | investigation | The investigation could not run, with the reason |
| `TRIAGE_VERIFIED` | verification | The proposed actions match the evidence and the rules |
| `TRIAGE_REJECTED` | verification | An action breaks a rule or lacks evidence, with the action number |
| `VERIFY_FAILED` | verification | The verification could not run, with the reason |
