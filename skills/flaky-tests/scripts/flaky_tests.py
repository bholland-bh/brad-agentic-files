#!/usr/bin/env python3
"""Find flaky and always-failing tests from the Codecov test analytics REST API.

Standard library only, written for Python 3.9 (/usr/bin/python3). Reads CODECOV_API_TOKEN
from the environment, never prints it, and writes nothing to disk.

Exit codes: 0 success (including "nothing found"), 2 usage error or missing token,
3 API error.
"""
import argparse
import collections
import contextlib
import datetime
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API_HOST = "api.codecov.io"
API_BASE = "https://" + API_HOST
NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")
LIST_RE = re.compile(r"^[A-Za-z0-9._,-]+$")
REQUEST_TIMEOUT = 60
MAX_RETRIES = 3
MAX_RETRY_WAIT = 30
PAGE_SIZE = 5000


class ApiError(Exception):
    """An API failure. The message holds a status and a path, never a header or token."""

    def __init__(self, status, path):
        Exception.__init__(self, "HTTP %s on %s" % (status, path))
        self.status = status
        self.path = path


# ---------------------------------------------------------------------------
# Time helpers
# ---------------------------------------------------------------------------

def parse_ts(value):
    """Parse an ISO-8601 UTC timestamp such as 2026-11-25T22:48:27.062298Z (Python 3.9 safe)."""
    text = str(value).strip()
    if text.endswith("Z"):
        text = text[:-1]
    text = re.sub(r"[+-]00:?00$", "", text)
    fraction = 0
    if "." in text:
        text, frac = text.split(".", 1)
        frac = re.sub(r"\D", "", frac)[:6]
        fraction = int(frac.ljust(6, "0")) if frac else 0
    parsed = datetime.datetime.strptime(text, "%Y-%m-%dT%H:%M:%S")
    return parsed.replace(microsecond=fraction, tzinfo=datetime.timezone.utc)


def iso(moment):
    return moment.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---------------------------------------------------------------------------
# Failure signature
# ---------------------------------------------------------------------------

_SIGNATURE_RULES = [
    (re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"), "<uuid>"),
    (re.compile(r"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?"), "<ts>"),
    (re.compile(r"\b\d{13}\b|\b\d{10}\b"), "<ts>"),
    (re.compile(r"(?:/tmp|/var/folders)/[^\s'\"):,]*"), "<tmp>"),
    (re.compile(r"#<Class:[^>]*>"), "#<obj>"),
    (re.compile(r"\b0x[0-9a-fA-F]+\b"), "<hex>"),
    (re.compile(r"\b(?=[0-9a-fA-F]*\d)(?=[0-9a-fA-F]*[a-fA-F])[0-9a-fA-F]{7,}\b"), "<hex>"),
    (re.compile(r"\d+"), "<n>"),
]


def signature(message):
    """Normalize the first non-empty line of a failure message so repeats group together."""
    line = ""
    for candidate in (message or "").splitlines():
        if candidate.strip():
            line = candidate.strip()
            break
    for pattern, replacement in _SIGNATURE_RULES:
        line = pattern.sub(replacement, line)
    line = re.sub(r"\s+", " ", line).strip()
    return line[:200]


# ---------------------------------------------------------------------------
# HTTP layer
# ---------------------------------------------------------------------------

class Client(object):
    def __init__(self, token, opener=None, sleep=None):
        self._token = token
        self._opener = opener or urllib.request.urlopen
        self._sleep = sleep or time.sleep

    def check_url(self, url):
        """Allow only api.codecov.io. An http next URL is upgraded to https. Raise otherwise."""
        parts = urllib.parse.urlsplit(url)
        if parts.scheme not in ("http", "https") or parts.hostname != API_HOST or parts.port not in (None, 80, 443):
            raise ApiError("refused (host not " + API_HOST + ")", parts.path or "/")
        return urllib.parse.urlunsplit(("https", API_HOST, parts.path, parts.query, ""))

    def get_json(self, url):
        url = self.check_url(url)
        path = urllib.parse.urlsplit(url).path
        attempt = 0
        while True:
            request = urllib.request.Request(
                url, headers={"Authorization": "Bearer " + self._token, "Accept": "application/json"}
            )
            try:
                response = self._opener(request, timeout=REQUEST_TIMEOUT)
                try:
                    return json.loads(response.read().decode("utf-8"))
                finally:
                    close = getattr(response, "close", None)
                    if close:
                        close()
            except urllib.error.HTTPError as err:
                if (err.code == 429 or err.code >= 500) and attempt < MAX_RETRIES:
                    attempt += 1
                    self._sleep(self._retry_wait(err, attempt))
                    continue
                raise ApiError(err.code, path)
            except urllib.error.URLError:
                raise ApiError("network error", path)
            except ValueError:
                raise ApiError("invalid JSON", path)

    @staticmethod
    def _retry_wait(err, attempt):
        header = None
        headers = getattr(err, "headers", None)
        if headers is not None:
            header = headers.get("Retry-After")
        try:
            return max(0, min(MAX_RETRY_WAIT, int(header)))
        except (TypeError, ValueError):
            return min(MAX_RETRY_WAIT, 2 ** attempt)

    def pages(self, path, params, since=None):
        """Yield result rows page by page. With `since`, stop at the first row older than it
        (the API returns rows newest first)."""
        url = API_BASE + path + "?" + urllib.parse.urlencode(params)
        while url:
            data = self.get_json(url)
            for row in data.get("results") or []:
                if since is not None and parse_ts(row["timestamp"]) < since:
                    return
                yield row
            url = data.get("next")


def repo_path(owner, repo=None):
    base = "/api/v2/github/" + urllib.parse.quote(owner, safe="")
    if repo is None:
        return base + "/repos/"
    return base + "/repos/" + urllib.parse.quote(repo, safe="") + "/test-analytics/"


# ---------------------------------------------------------------------------
# Data collection
# ---------------------------------------------------------------------------

def discover_repos(client, owner, since):
    """Return (repos, skipped): active repos with a failure inside the window."""
    names = []
    for row in client.pages(repo_path(owner), {"page_size": 100, "active": "true"}):
        names.append(row["name"])
    repos, skipped = [], []
    for name in names:
        try:
            data = client.get_json(
                API_BASE + repo_path(owner, name) + "?" + urllib.parse.urlencode({"outcome": "failure", "page_size": 1})
            )
        except ApiError as err:
            if err.status == 404:
                skipped.append({"repo": name, "reason": "HTTP 404"})
                continue
            raise
        results = data.get("results") or []
        if data.get("count", 0) > 0 and results and parse_ts(results[0]["timestamp"]) >= since:
            repos.append(name)
    return repos, skipped


def fetch_repo(client, owner, repo, since, max_commits):
    """Fetch failures in the window and the passes for the newest failing commits.

    Return (rows, stats). rows is a list of dicts with test fields, outcome ('fail' or 'pass'),
    commit_sha, branch, upload_id and ts (datetime).
    """
    path = repo_path(owner, repo)
    failures = []
    for outcome in ("failure", "error"):
        for row in client.pages(path, {"outcome": outcome, "page_size": PAGE_SIZE}, since=since):
            failures.append(row)
    newest = {}
    for row in failures:
        stamp = parse_ts(row["timestamp"])
        sha = row["commit_sha"]
        if sha not in newest or stamp > newest[sha]:
            newest[sha] = stamp
    ordered = sorted(newest, key=lambda sha: newest[sha], reverse=True)
    kept = ordered[:max_commits]
    kept_set = set(kept)
    truncated = len(ordered) > len(kept)
    rows = []
    fail_ids = set()
    for row in failures:
        if row["commit_sha"] in kept_set:
            fail_ids.add(row["test_id"])
            rows.append(_normalize(row, "fail"))
    for sha in kept:
        for row in client.pages(path, {"commit_sha": sha, "outcome": "pass", "page_size": PAGE_SIZE}):
            if row["test_id"] in fail_ids:
                rows.append(_normalize(row, "pass"))
    stats = {
        "failures_in_window": len(failures),
        "commits_with_failures": len(ordered),
        "commits_checked": len(kept),
        "truncated": truncated,
    }
    return rows, stats


def _normalize(row, outcome):
    return {
        "test_id": row["test_id"],
        "name": row.get("computed_name") or row.get("name") or "",
        "classname": row.get("classname") or "",
        "filename": row.get("filename") or row.get("testsuite") or "",
        "testsuite": row.get("testsuite") or "",
        "outcome": outcome,
        "commit_sha": row["commit_sha"],
        "branch": row.get("branch") or "",
        "upload_id": row.get("upload_id"),
        "message": row.get("failure_message") or "",
        "ts": parse_ts(row["timestamp"]),
    }


# ---------------------------------------------------------------------------
# Analysis (pure functions)
# ---------------------------------------------------------------------------

def count_transitions(outcomes):
    return sum(1 for a, b in zip(outcomes, outcomes[1:]) if a != b)


def analyze(repo, rows, min_always_fail):
    """Classify the tests of one repo. Return (flaky, always_failing, insufficient_count)."""
    tests = collections.OrderedDict()
    for row in rows:
        tests.setdefault(row["test_id"], []).append(row)
    flaky, always, insufficient = [], [], 0
    for test_id, test_rows in tests.items():
        by_commit = collections.OrderedDict()
        for row in test_rows:
            entry = by_commit.setdefault(
                row["commit_sha"],
                {"fail": set(), "pass": set(), "branch": row["branch"], "ts": row["ts"]},
            )
            entry[row["outcome"]].add(row["upload_id"])
            if row["ts"] > entry["ts"]:
                entry["ts"] = row["ts"]
        flips = []
        for sha, entry in by_commit.items():
            if entry["fail"] and entry["pass"]:
                flips.append({
                    "commit_sha": sha,
                    "branch": entry["branch"],
                    "fail_uploads": len(entry["fail"]),
                    "pass_uploads": len(entry["pass"]),
                })
        by_branch = collections.OrderedDict()
        for sha, entry in by_commit.items():
            if entry["fail"] and entry["pass"]:
                continue  # covered by the same-commit signal
            by_branch.setdefault(entry["branch"], []).append((entry["ts"], sha, "fail" if entry["fail"] else "pass"))
        intermittent = []
        for branch, seq in by_branch.items():
            seq.sort()
            outcomes = [item[2] for item in seq]
            transitions = count_transitions(outcomes)
            if transitions >= 2:
                intermittent.append({
                    "branch": branch,
                    "transitions": transitions,
                    "fail_commits": outcomes.count("fail"),
                    "pass_commits": outcomes.count("pass"),
                    "first_sha": seq[0][1],
                    "last_sha": seq[-1][1],
                })
        fail_rows = [r for r in test_rows if r["outcome"] == "fail"]
        fail_commits = set(r["commit_sha"] for r in fail_rows)
        branches = set(r["branch"] for r in fail_rows)
        last_failure = max(r["ts"] for r in fail_rows)
        first_failure = min(r["ts"] for r in fail_rows)
        sample = fail_rows[0]
        if flips or intermittent:
            groups = collections.OrderedDict()
            for r in sorted(fail_rows, key=lambda r: r["ts"], reverse=True):
                sig = signature(r["message"])
                if sig not in groups:
                    groups[sig] = {"signature": sig, "count": 0, "example": r["message"].strip()[:300]}
                groups[sig]["count"] += 1
            score = 2 * len(flips) + sum(i["transitions"] for i in intermittent) + len(branches)
            flaky.append({
                "repo": repo,
                "test_id": test_id,
                "name": sample["name"],
                "classname": sample["classname"],
                "filename": sample["filename"],
                "testsuites": sorted(set(r["testsuite"] for r in test_rows if r["testsuite"])),
                "score": score,
                "distinct_commits": len(fail_commits),
                "distinct_branches": len(branches),
                "last_failure": iso(last_failure),
                "same_commit_flips": flips,
                "intermittent": intermittent,
                "signatures": sorted(groups.values(), key=lambda g: -g["count"]),
                "_last": last_failure,
            })
        elif not any(entry["pass"] for entry in by_commit.values()) and len(fail_commits) >= min_always_fail:
            newest_fail = sorted(fail_rows, key=lambda r: r["ts"], reverse=True)[0]
            always.append({
                "repo": repo,
                "test_id": test_id,
                "name": sample["name"],
                "filename": sample["filename"],
                "failed_commits": len(fail_commits),
                "first_seen": iso(first_failure),
                "last_seen": iso(last_failure),
                "signature": signature(newest_fail["message"]),
            })
        else:
            insufficient += 1
    return flaky, always, insufficient


def build_report(owner, days, since, now, repo_results, skipped, top):
    """Combine per-repo results into the report dict."""
    flaky, always, repos = [], [], []
    for repo, stats, repo_flaky, repo_always, insufficient in repo_results:
        flaky.extend(repo_flaky)
        always.extend(repo_always)
        entry = {"repo": repo}
        entry.update(stats)
        entry["insufficient_evidence"] = insufficient
        repos.append(entry)
    flaky.sort(key=lambda item: (-item["score"], -item["_last"].timestamp()))
    flaky = flaky[:top]
    for item in flaky:
        item.pop("_last", None)
    always.sort(key=lambda item: (-item["failed_commits"], item["repo"], item["test_id"]))
    return {
        "generated_at": iso(now),
        "owner": owner,
        "window_days": days,
        "since": iso(since),
        "repos": repos,
        "skipped_repos": skipped,
        "flaky": flaky,
        "always_failing": always,
    }


def _cell(value):
    return str(value).replace("|", "\\|").replace("\n", " ")


def render_markdown(report):
    lines = [
        "# Flaky test report: %s" % report["owner"],
        "",
        "Window: %d days (since %s), generated %s." % (report["window_days"], report["since"], report["generated_at"]),
        "",
        "## Repos",
        "",
        "| Repo | Failures | Commits with failures | Commits checked | Truncated | Insufficient evidence |",
        "| -- | -- | -- | -- | -- | -- |",
    ]
    for repo in report["repos"]:
        lines.append("| %s | %d | %d | %d | %s | %d |" % (
            _cell(repo["repo"]), repo["failures_in_window"], repo["commits_with_failures"],
            repo["commits_checked"], "yes" if repo["truncated"] else "no", repo["insufficient_evidence"]))
    if report["skipped_repos"]:
        lines += ["", "Skipped: " + ", ".join("%s (%s)" % (s["repo"], s["reason"]) for s in report["skipped_repos"])]
    lines += ["", "## Flaky candidates", ""]
    if report["flaky"]:
        lines += [
            "| Repo | Test | File | Score | Same-commit flips | Branches | Last failure | Signature |",
            "| -- | -- | -- | -- | -- | -- | -- | -- |",
        ]
        for item in report["flaky"]:
            sig = item["signatures"][0]["signature"] if item["signatures"] else ""
            lines.append("| %s | %s | %s | %d | %d | %d | %s | %s |" % (
                _cell(item["repo"]), _cell(item["name"]), _cell(item["filename"]), item["score"],
                len(item["same_commit_flips"]), item["distinct_branches"], item["last_failure"], _cell(sig)))
    else:
        lines.append("None.")
    lines += ["", "## Always failing", ""]
    if report["always_failing"]:
        lines += [
            "| Repo | Test | File | Failed commits | First seen | Last seen | Signature |",
            "| -- | -- | -- | -- | -- | -- | -- |",
        ]
        for item in report["always_failing"]:
            lines.append("| %s | %s | %s | %d | %s | %s | %s |" % (
                _cell(item["repo"]), _cell(item["name"]), _cell(item["filename"]), item["failed_commits"],
                item["first_seen"], item["last_seen"], _cell(item["signature"])))
    else:
        lines.append("None.")
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def build_parser():
    parser = argparse.ArgumentParser(description="Find flaky tests from Codecov test analytics.")
    parser.add_argument("--owner", required=True, help="GitHub owner (organization) in Codecov")
    parser.add_argument("--repos", help="comma-separated repo names (default: discover repos with failures)")
    parser.add_argument("--days", type=int, default=14, help="look-back window in days")
    parser.add_argument("--max-commits", type=int, default=100, help="newest failing commits per repo to check")
    parser.add_argument("--min-always-fail", type=int, default=3, help="distinct failing commits for always-failing")
    parser.add_argument("--top", type=int, default=10, help="flaky candidates returned across repos")
    parser.add_argument("--format", choices=("json", "markdown"), default="json")
    parser.add_argument("--check-auth", action="store_true", help="make one request and print the auth result")
    return parser


def main(argv=None, env=None, opener=None, out=None, err=None, now=None, sleep=None):
    out = out or sys.stdout
    err = err or sys.stderr
    env = os.environ if env is None else env
    try:
        with contextlib.redirect_stderr(err):
            args = build_parser().parse_args(argv)
    except SystemExit as exit_info:
        return 2 if exit_info.code not in (0, None) else 0
    if not NAME_RE.match(args.owner):
        err.write("usage: --owner may contain only letters, digits, '.', '_' and '-'\n")
        return 2
    repos = None
    if args.repos:
        if not LIST_RE.match(args.repos):
            err.write("usage: --repos may contain only letters, digits, '.', '_', '-' and ','\n")
            return 2
        repos = [r for r in args.repos.split(",") if r]
        if not repos or not all(NAME_RE.match(r) for r in repos):
            err.write("usage: invalid name in --repos\n")
            return 2
    if args.days < 1 or args.max_commits < 1 or args.min_always_fail < 1 or args.top < 1:
        err.write("usage: --days, --max-commits, --min-always-fail and --top must be at least 1\n")
        return 2
    token = env.get("CODECOV_API_TOKEN")
    if not token:
        err.write("error: environment variable CODECOV_API_TOKEN is not set\n")
        return 2
    client = Client(token, opener=opener, sleep=sleep)
    if args.check_auth:
        try:
            client.get_json(API_BASE + repo_path(args.owner) + "?" + urllib.parse.urlencode({"page_size": 1}))
        except ApiError as exc:
            out.write("auth failed: HTTP %s\n" % exc.status)
            return 3
        out.write("auth ok\n")
        return 0
    now = now or datetime.datetime.now(datetime.timezone.utc)
    since = now - datetime.timedelta(days=args.days)
    try:
        skipped = []
        if repos is None:
            repos, skipped = discover_repos(client, args.owner, since)
        results = []
        for repo in repos:
            try:
                rows, stats = fetch_repo(client, args.owner, repo, since, args.max_commits)
            except ApiError as exc:
                if exc.status == 404:
                    skipped.append({"repo": repo, "reason": "HTTP 404"})
                    continue
                raise
            flaky, always, insufficient = analyze(repo, rows, args.min_always_fail)
            results.append((repo, stats, flaky, always, insufficient))
    except ApiError as exc:
        err.write("error: %s\n" % exc)
        return 3
    report = build_report(args.owner, args.days, since, now, results, skipped, args.top)
    if args.format == "markdown":
        out.write(render_markdown(report))
    else:
        out.write(json.dumps(report, indent=2) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
