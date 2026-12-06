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

A pending approval gate (APPROVAL_GATES, a review bot status and not CI) doesn't hold the job.

Needs `gh` signed in. Installed by install.sh into ~/.kiro/crew/crons. Keep the syntax Python 3.9
compatible and use only the standard library plus kiro_crew.cron_script: the unit tests run on the
system Python.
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
MAX_NAMES = 10
MAX_NAME_CHARS = 60

_REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
_SHA_RE = re.compile(r"^[0-9a-f]{40}$")
_UNSAFE_NAME_CHARS = re.compile(r"[^A-Za-z0-9 ._/:()-]")


def _gh(args):
    """Run gh without a shell. Return (returncode, stdout, stderr)."""
    result = subprocess.run(["gh", *args], capture_output=True, text=True, timeout=30)
    return result.returncode, result.stdout, result.stderr


def _done(text):
    return Done("%s %s" % (text, ACT_LINE))


def _clean_name(name):
    return _UNSAFE_NAME_CHARS.sub("_", str(name))[:MAX_NAME_CHARS]


def _names(names):
    cleaned = [_clean_name(name) for name in names[:MAX_NAMES]]
    text = ", ".join(cleaned)
    if len(names) > MAX_NAMES:
        text += ", and %d more" % (len(names) - MAX_NAMES)
    return text


def _parse_args(message):
    try:
        args = json.loads(message)
    except (TypeError, ValueError):
        return None
    if not isinstance(args, dict):
        return None
    repo, pr, sha, armed_at = (args.get(key) for key in ("repo", "pr", "sha", "armed_at"))
    if not isinstance(repo, str) or not _REPO_RE.match(repo):
        return None
    if not isinstance(pr, int) or isinstance(pr, bool) or pr <= 0:
        return None
    if not isinstance(sha, str) or not _SHA_RE.match(sha):
        return None
    if not isinstance(armed_at, int) or isinstance(armed_at, bool):
        return None
    return repo, pr, sha, armed_at


def _read_checks(gh, repo, pr):
    rc, out, err = gh(["pr", "checks", str(pr), "-R", repo, "--json", "name,bucket"])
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
    args = _parse_args(message)
    if args is None:
        raise _done("CI watch: bad arguments; job removed.")
    repo, pr, sha, armed_at = args
    label = "CI watch %s#%d" % (repo, pr)
    short = sha[:7]
    current = now()

    if current >= armed_at + TIMEOUT_SECS:
        raise _done(
            "%s: still pending on %s after %d minutes. A required check or an unlisted approval gate may be holding it."
            % (label, short, TIMEOUT_SECS // 60)
        )

    rc, out, err = gh(["pr", "view", str(pr), "-R", repo, "--json", "state,headRefOid"])
    if rc != 0:
        raise RuntimeError("gh pr view failed (exit %s): %s" % (rc, err.strip()[:200]))
    view = json.loads(out)
    if view.get("state") in ("MERGED", "CLOSED"):
        raise _done("%s: the pull request is %s. Stopped." % (label, view["state"].lower()))
    head = view.get("headRefOid")
    if head != sha:
        raise _done("%s: the head moved from %s to %s." % (label, short, str(head)[:7]))

    checks = _read_checks(gh, repo, pr)
    gates = [c for c in checks if str(c.get("name", "")).startswith(APPROVAL_GATES)]
    ci = [c for c in checks if c not in gates]

    if not ci:
        if current >= armed_at + NO_CHECKS_SECS:
            raise _done("%s: no checks reported on %s in %d minutes." % (label, short, NO_CHECKS_SECS // 60))
        raise Skip()
    if any(c.get("bucket") == "pending" for c in ci) or current < armed_at + MIN_WAIT_SECS:
        raise Skip()

    passed = [c for c in ci if c.get("bucket") == "pass"]
    failed = [c.get("name", "") for c in ci if c.get("bucket") == "fail"]
    other = [c for c in ci if c.get("bucket") in ("skipping", "cancel")]
    text = "%s: checks finished on %s: %d passed, %d failed" % (label, short, len(passed), len(failed))
    if failed:
        text += " (%s)" % _names(failed)
    text += ", %d skipped or cancelled." % len(other)
    waiting = [c.get("name", "") for c in gates if c.get("bucket") == "pending"]
    if waiting:
        text += " Awaiting approval: %s." % _names(waiting)
    raise _done(text)


def run(ctx):
    check(ctx.message, gh=_gh, now=time.time)
