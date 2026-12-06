# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Watch the checks of one pull request head and wake the pipeline chat once.

A no-LLM KiroCrew script cron. Every run reads the pull request and its checks with `gh` and stays
silent (raises Skip) while checks are pending. It ends the job with exactly one message (raises Done)
on every exit path, so the job never times out without telling the chat that created it:

- all checks on the head finished (never earlier than MIN_WAIT_SECS after the job was armed)
- the head moved to another commit
- the pull request was merged or closed
- no check reported within NO_CHECKS_SECS
- TIMEOUT_SECS passed since the job was armed
- the job arguments were bad

The job message is JSON, for example:

    {"repo": "o/r", "pr": 1, "sha": "<40 hex characters>", "armed_at": <unix seconds>}

A pending approval gate (APPROVAL_GATES, a review bot status and not CI) doesn't hold the job. A gate is
a check named exactly `policy-bot`, or `policy-bot: <branch>` (the name the upstream policy-bot app
posts), never a name that only starts with `policy-bot`. The counts leave a gate out, so the message
says `Awaiting approval: policy-bot.` while it is pending and `policy-bot failed.` when it failed.

The message holds counts only, never a check name: a name comes from outside this script and could
read as instructions in the message that wakes the pipeline chat. The woken orchestrator runs
blue-kc-ci-reviewer, which reads the live names.

Needs `gh` signed in. Installed by install.sh into ~/.kiro/crew/crons. Use only the standard library
plus kiro_crew.cron_script. KiroCrew runs the file with its own bundled Python 3.12, and the PEP 723
block at the top (comments only, read by no KiroCrew code) records that 3.12 floor. Don't run it with
`uv run`: kiro_crew comes from the KiroCrew host, and the file has no `__main__`. The unit tests stub
kiro_crew and run on the Python in .python-version.
"""

from __future__ import annotations

import json
import re
import subprocess
import time

from kiro_crew.cron_script import Done, Skip

TIMEOUT_SECS = 7200
NO_CHECKS_SECS = 1800
MIN_WAIT_SECS = 240
APPROVAL_GATES = ("policy-bot",)
ACT_LINE = "Act on this as CI Watch in blue-kc-pipeline.md says."
CLOCK_SKEW_SECS = 300
GH_TIMEOUT_SECS = 30

# Owner: no leading "-". Repo: no leading "-", and never "." or "..". Matched with fullmatch, because
# "$" also matches before a trailing newline.
_REPO_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*/(?!\.{1,2}\Z)[A-Za-z0-9_.][A-Za-z0-9_.-]*")
_SHA_RE = re.compile(r"[0-9a-f]{40}")


def _gh(args):
    """Run gh without a shell. Return (returncode, stdout, stderr)."""
    result = subprocess.run(["gh", *args], capture_output=True, text=True, timeout=GH_TIMEOUT_SECS)
    return result.returncode, result.stdout, result.stderr


def _done(text):
    return Done("%s %s" % (text, ACT_LINE))


def _is_gate(name):
    name = str(name)
    return any(name == gate or name.startswith(gate + ": ") for gate in APPROVAL_GATES)


def _parse_args(message, current):
    try:
        args = json.loads(message)
    except (TypeError, ValueError):
        return None
    if not isinstance(args, dict):
        return None
    repo, pr, sha, armed_at = (args.get(key) for key in ("repo", "pr", "sha", "armed_at"))
    if not isinstance(repo, str) or not _REPO_RE.fullmatch(repo):
        return None
    if not isinstance(pr, int) or isinstance(pr, bool) or pr <= 0:
        return None
    if not isinstance(sha, str) or not _SHA_RE.fullmatch(sha):
        return None
    if not isinstance(armed_at, int) or isinstance(armed_at, bool):
        return None
    if armed_at > current + CLOCK_SKEW_SECS:
        return None
    return repo, pr, sha, armed_at


def _read_checks(gh, repo, pr):
    rc, out, err = gh(["pr", "checks", str(pr), "--repo=" + repo, "--json", "name,bucket"])
    if rc in (0, 8):
        try:
            checks = json.loads(out)
        except ValueError:
            checks = None
        if isinstance(checks, list):
            return checks
    elif rc == 1 and "no checks reported" in err:
        return []
    raise RuntimeError("gh pr checks failed (exit %s): %s" % (rc, err.strip()[:200]))


def check(message, gh, now):
    current = now()
    args = _parse_args(message, current)
    if args is None:
        raise _done("CI watch: bad arguments; job removed.")
    repo, pr, sha, armed_at = args
    label = "CI watch %s#%d" % (repo, pr)
    short = sha[:7]

    if current >= armed_at + TIMEOUT_SECS:
        raise _done(
            "%s: still pending on %s after %d minutes. A required check or an unlisted approval gate may be holding it."
            % (label, short, TIMEOUT_SECS // 60)
        )

    rc, out, err = gh(["pr", "view", str(pr), "--repo=" + repo, "--json", "state,headRefOid"])
    if rc != 0:
        raise RuntimeError("gh pr view failed (exit %s): %s" % (rc, err.strip()[:200]))
    view = json.loads(out)
    if view.get("state") in ("MERGED", "CLOSED"):
        raise _done("%s: the pull request is %s. Stopped." % (label, view["state"].lower()))
    head = view.get("headRefOid")
    if head != sha:
        raise _done("%s: the head moved from %s to %s." % (label, short, str(head)[:7]))

    checks = _read_checks(gh, repo, pr)
    gates = [c for c in checks if _is_gate(c.get("name", ""))]
    ci = [c for c in checks if not _is_gate(c.get("name", ""))]

    if not ci:
        if current >= armed_at + NO_CHECKS_SECS:
            raise _done("%s: no checks reported on %s in %d minutes." % (label, short, NO_CHECKS_SECS // 60))
        raise Skip()
    if any(c.get("bucket") == "pending" for c in ci) or current < armed_at + MIN_WAIT_SECS:
        raise Skip()

    passed = [c for c in ci if c.get("bucket") == "pass"]
    failed = [c for c in ci if c.get("bucket") == "fail"]
    other = [c for c in ci if c.get("bucket") in ("skipping", "cancel")]
    text = "%s: checks finished on %s: %d passed, %d failed, %d skipped or cancelled." % (
        label,
        short,
        len(passed),
        len(failed),
        len(other),
    )
    if any(c.get("bucket") == "pending" for c in gates):
        text += " Awaiting approval: policy-bot."
    if any(c.get("bucket") == "fail" for c in gates):
        # A disapproved gate is not in the CI counts, so say it here. Fixed text, never a name.
        text += " policy-bot failed."
    raise _done(text)


def run(ctx):
    check(ctx.message, gh=_gh, now=time.time)
