# Flaky test causes

Pick one category per test. Quote the signature or the `file:line` that supports it. Use `unknown` when nothing does.

| Category | Signature hints | Resolution steps |
| -- | -- | -- |
| Order dependence | Passes alone, fails in the full suite. Failures differ by seed or shard. Leaked globals, class variables, cached singletons | Run the file alone and with the failing seed. Reset shared state in a setup or teardown hook. Stop sharing mutable fixtures |
| Time or date | Failures near midnight, month ends, DST changes, or on a certain weekday. Comparisons with the current time or time zone | Freeze or inject the clock. Use fixed dates in fixtures. Compare in UTC |
| Shared database or Redis state | Unique constraint errors, unexpected row counts, stale cache keys, deadlocks. Parallel workers sharing one database | Use transactions or truncation per test. Give each parallel worker its own database or key namespace. Create the data the test needs inside the test |
| Network or external service | Connection refused, DNS errors, timeouts, HTTP 5xx from a third party | Stub the service at the HTTP layer. Add a contract test that runs separately. Retry only in the client code under test, never in the test |
| Async or timing | Exceeded timeout waiting for a callback, element not found yet, fixed sleeps, race on a background job | Wait on a condition instead of sleeping. Await the promise or flush the queue. Raise a timeout only after finding the cause |
| Resource limits | Out of memory, killed, no space left, too many open files, slow only on CI agents | Reduce the memory or file use of the test. Lower the parallelism. Raise the CI agent limits (infrastructure ticket) |
| Unknown | No pattern in the signatures, branches, or timing | Add logging or a seed to the failing test, collect two more failures, then re-triage |

## Done condition

A test is fixed when it has no fail and pass on the same commit, and no intermittent failures on a branch, for 14 days after the fix merges.
