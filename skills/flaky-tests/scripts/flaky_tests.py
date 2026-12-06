#!/usr/bin/env -S uv run --no-config --script
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Find flaky and always-failing tests from the Codecov test analytics REST API.

Standard library only, run as `uv run --no-config --script` (PEP 723 metadata above: Python 3.12 or
later, no dependencies to install). Reads CODECOV_API_TOKEN from the environment, never prints it,
and writes nothing to disk. Progress lines (repository name cut to 40 characters and failure count,
never a test name) go to stderr: one for each of the first 40 repositories, then one for every 25th,
at most 60 in all, and a final `scanned <n> repositories`. The report is printed only at the end. A
run was measured once against the live API at about 3 minutes for the largest repository and about
9 minutes for the whole scan; expect it to vary.

The agent's shell tool cannot read output past 30,000 characters, and it sees stdout and stderr
together. The report (stdout) stays under OUTPUT_LIMIT characters and stderr under about 5,000, so
the total stays under 28,000: lists are capped, the counts stay totals, and a final guard trims
further and sets "output_truncated" when needed.

Exit codes: 0 success (including "nothing found"), 2 usage error or missing token,
3 API error (HTTP, network, redirect, or paging limit).
"""
import argparse
import collections
import contextlib
import datetime
import http.client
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
NAME_RE = re.compile(r"[A-Za-z0-9._-]+")  # used with fullmatch: `$` would accept a trailing newline
LIST_RE = re.compile(r"[A-Za-z0-9._,-]+")
REQUEST_TIMEOUT = 60
MAX_RETRIES = 3
MAX_RETRY_WAIT = 30
PAGE_SIZE = 5000
MAX_PAGES = 2000
MIN_DAYS = 1
MAX_DAYS = 90

# Output bounds. The shell tool saves output of 30,000 characters or more to a file the agent can't
# read, and the agent sees stdout and stderr together. The report (stdout) is capped at OUTPUT_LIMIT
# and stderr stays under about 5,000 characters (see the progress limits below), so the total stays
# under 28,000. Per-test lists keep the newest entries, and the matching *_count fields keep the
# totals.
OUTPUT_LIMIT = 22000
MAX_FLIPS = 3
MAX_INTERMITTENT = 3
MAX_SIGNATURES = 3
MAX_TESTSUITES = 2
MAX_ALWAYS_FAILING = 25
MAX_SKIPPED = 20
MAX_REPO_CHARS = 100
MAX_ID_CHARS = 100
MAX_NAME_CHARS = 120
MAX_CLASS_CHARS = 60
MAX_BRANCH_CHARS = 60
MAX_OWNER_CHARS = 100
SIGNATURE_INPUT_CHARS = 1000
SIGNATURE_CHARS = 200
# stderr bounds. A progress line is at most about 70 characters, so 60 lines, the discovery lines and
# one error line (at most MAX_ERROR_CHARS) stay under 5,000 characters.
PROGRESS_FIRST = 40  # repositories that each get a progress line
PROGRESS_EVERY = 25  # after those, one line per this many repositories
PROGRESS_MAX_LINES = 60
MAX_PROGRESS_REPO_CHARS = 40
MAX_ERROR_CHARS = 300


class ApiError(Exception):
    """An API failure. The message holds a status and a path, never a header or token."""

    def __init__(self, status, path):
        self.label = "HTTP %s" % status if isinstance(status, int) else str(status)
        Exception.__init__(self, "%s on %s" % (self.label, path))
        self.status = status
        self.path = path


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Never follow a redirect: urllib would copy the Authorization header to the new location."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


# ---------------------------------------------------------------------------
# Time helpers
# ---------------------------------------------------------------------------

def parse_ts(value):
    """Parse an ISO-8601 UTC timestamp such as 2026-11-25T22:48:27.062298Z."""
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
    # Credentials and personal data first: scheme://user:pass@host, email addresses.
    (re.compile(r"(?P<scheme>[A-Za-z][A-Za-z0-9+.-]*://)[^\s/@:]+(?::[^\s/]*)?@"), r"\g<scheme><cred>@"),
    # The lookbehind makes a match start only at the start of a run, so a long run without an "@"
    # costs one scan instead of one scan per start position.
    (re.compile(r"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"), "<email>"),
    # An Authorization header: the value is one or two words (a scheme and a credential).
    (re.compile(r"(?i)\b(?:proxy-)?authorization\b[\"']?\s*[:=]\s*\S+(?:\s+\S+)?"), "<secret>"),
    # A secret keyword with a separator and a value (password=..., token: ..., "password" => ...).
    # The keyword may follow an underscore (DB_PASSWORD, client_secret) but not a letter or digit.
    # The separator is required, so prose such as "token expired" keeps its words.
    (re.compile(
        r"(?i)(?<![A-Za-z0-9])(?:password|passwd|pwd|secret|token|api[_-]?key)(?![A-Za-z0-9])[\"']?\s*(?:=>|[:=])\s*\S+"
    ), "<secret>"),
    (re.compile(r"(?i)\bbearer\s+\S+"), "<secret>"),
    (re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"), "<uuid>"),
    (re.compile(r"(?:/tmp|/var/folders)/[^\s'\"):,]*"), "<tmp>"),
    # Base64-like or token-like runs of 24 or more characters that contain a digit.
    (re.compile(r"(?<![A-Za-z0-9_+/=-])(?=[A-Za-z0-9_+/=-]*\d)[A-Za-z0-9_+/=-]{24,}"), "<token>"),
    (re.compile(r"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?"), "<ts>"),
    (re.compile(r"\b\d{13}\b|\b\d{10}\b"), "<ts>"),
    (re.compile(r"#<Class:[^>]*>"), "#<obj>"),
    (re.compile(r"\b0x[0-9a-fA-F]+\b"), "<hex>"),
    (re.compile(r"\b(?=[0-9a-fA-F]*\d)(?=[0-9a-fA-F]*[a-fA-F])[0-9a-fA-F]{7,}\b"), "<hex>"),
    (re.compile(r"\d+"), "<n>"),
]


_CUT_DELIMITERS = ",;\"'()[]{}<>|"


def signature(message):
    """Normalize the first non-empty line of a failure message so repeats group together."""
    line = ""
    for candidate in (message or "").splitlines():
        if candidate.strip():
            line = candidate.strip()
            break
    if len(line) > SIGNATURE_INPUT_CHARS:
        # Bound the work of the rules below: the URL credential rule can't take a lookbehind, so it
        # takes quadratic time on a long run of scheme characters. A cut inside a word could leave
        # a partial secret that no rule matches, so the cut word is dropped. With no whitespace in
        # the first 1000 characters, only the trailing run after the last delimiter is dropped
        # (or the whole line, shown as "<long line>", when there is no delimiter).
        cut = line[:SIGNATURE_INPUT_CHARS]
        if not line[SIGNATURE_INPUT_CHARS].isspace() and not cut[-1].isspace():
            head = cut.rsplit(None, 1)
            if len(head) == 2:
                cut = head[0]
            else:
                last = max(cut.rfind(char) for char in _CUT_DELIMITERS)
                cut = cut[:last + 1] or "<long line>"
        line = cut
    for pattern, replacement in _SIGNATURE_RULES:
        line = pattern.sub(replacement, line)
    line = re.sub(r"\s+", " ", line).strip()
    return line[:SIGNATURE_CHARS]


# ---------------------------------------------------------------------------
# HTTP layer
# ---------------------------------------------------------------------------

class Client(object):
    def __init__(self, token, opener=None, sleep=None):
        self._token = token
        self._opener = opener or urllib.request.build_opener(NoRedirect()).open
        self._sleep = sleep or time.sleep

    def check_url(self, url):
        """Allow only api.codecov.io. An http next URL is upgraded to https. Raise otherwise."""
        try:
            parts = urllib.parse.urlsplit(url)
            port = parts.port
        except ValueError:
            raise ApiError("refused (malformed URL)", "/") from None
        if parts.scheme not in ("http", "https") or parts.hostname != API_HOST or port not in (None, 80, 443):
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
                    body = response.read()
                finally:
                    close = getattr(response, "close", None)
                    if close:
                        close()
            except urllib.error.HTTPError as err:
                # The error is also the response: close it so its connection is released now,
                # not at garbage collection. The code and headers stay readable after close.
                err.close()
                if (err.code == 429 or err.code >= 500) and attempt < MAX_RETRIES:
                    attempt += 1
                    self._sleep(self._retry_wait(err, attempt))
                    continue
                # `from None` everywhere below: a chained exception can carry request details, and
                # http.client puts a rejected header value (the bearer token) in its ValueError.
                raise ApiError(err.code, path) from None
            except (OSError, http.client.HTTPException):
                # URLError, socket.timeout, ConnectionResetError, IncompleteRead and similar.
                if attempt < MAX_RETRIES:
                    attempt += 1
                    self._sleep(min(MAX_RETRY_WAIT, 2 ** attempt))
                    continue
                raise ApiError("network error", path) from None
            except ValueError:
                # Raised by http.client for a header value with a newline or control character,
                # which means CODECOV_API_TOKEN is malformed. Never retried, never echoed.
                raise ApiError("request rejected (check that CODECOV_API_TOKEN has no control characters)",
                               path) from None
            try:
                return json.loads(body.decode("utf-8"))
            except ValueError:
                raise ApiError("invalid JSON", path) from None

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
        fetched = 0
        while url:
            fetched += 1
            if fetched > MAX_PAGES:
                raise ApiError("page limit of %d exceeded" % MAX_PAGES, path)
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
            for outcome in ("failure", "error"):
                data = client.get_json(
                    API_BASE + repo_path(owner, name) + "?" + urllib.parse.urlencode({"outcome": outcome, "page_size": 1})
                )
                results = data.get("results") or []
                if data.get("count", 0) > 0 and results and parse_ts(results[0]["timestamp"]) >= since:
                    repos.append(name)
                    break
        except ApiError as err:
            if err.status == 404:
                skipped.append({"repo": name, "reason": "HTTP 404"})
                continue
            raise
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


def _clip(value, limit):
    """Cut a free-text field (names, branches) so one long value can't use the output budget."""
    return str(value)[:limit]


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
        flips = []  # (newest row time, sha, entry); only the newest few are reported
        for sha, entry in by_commit.items():
            if entry["fail"] and entry["pass"]:
                flips.append((entry["ts"], sha, {
                    "commit_sha": sha,
                    "branch": _clip(entry["branch"], MAX_BRANCH_CHARS),
                    "fail_uploads": len(entry["fail"]),
                    "pass_uploads": len(entry["pass"]),
                }))
        by_branch = collections.OrderedDict()
        for sha, entry in by_commit.items():
            if entry["fail"] and entry["pass"]:
                continue  # covered by the same-commit signal
            by_branch.setdefault(entry["branch"], []).append((entry["ts"], sha, "fail" if entry["fail"] else "pass"))
        intermittent = []  # (newest commit time, branch, entry); only the newest few are reported
        for branch, seq in by_branch.items():
            seq.sort()
            outcomes = [item[2] for item in seq]
            transitions = count_transitions(outcomes)
            if transitions >= 2:
                intermittent.append((seq[-1][0], branch, {
                    "branch": _clip(branch, MAX_BRANCH_CHARS),
                    "transitions": transitions,
                    "fail_commits": outcomes.count("fail"),
                    "pass_commits": outcomes.count("pass"),
                    "first_sha": seq[0][1],
                    "last_sha": seq[-1][1],
                }))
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
                    groups[sig] = {"signature": sig, "count": 0}
                groups[sig]["count"] += 1
            # The score uses every flip and branch change. The reported lists keep the newest few.
            score = 2 * len(flips) + sum(i[2]["transitions"] for i in intermittent) + len(branches)
            flips.sort(key=lambda item: (item[0], item[1]), reverse=True)
            intermittent.sort(key=lambda item: (item[0], item[1]), reverse=True)
            signatures = sorted(groups.values(), key=lambda g: -g["count"])
            suites = sorted(set(r["testsuite"] for r in test_rows if r["testsuite"]))
            flaky.append({
                "repo": _clip(repo, MAX_REPO_CHARS),
                "test_id": _clip(test_id, MAX_ID_CHARS),
                "name": _clip(sample["name"], MAX_NAME_CHARS),
                "classname": _clip(sample["classname"], MAX_CLASS_CHARS),
                "filename": _clip(sample["filename"], MAX_NAME_CHARS),
                "testsuites": [_clip(s, MAX_NAME_CHARS) for s in suites[:MAX_TESTSUITES]],
                "score": score,
                "distinct_commits": len(fail_commits),
                "distinct_branches": len(branches),
                "last_failure": iso(last_failure),
                "same_commit_flip_count": len(flips),
                "same_commit_flips": [item[2] for item in flips[:MAX_FLIPS]],
                "intermittent_count": len(intermittent),
                "intermittent": [item[2] for item in intermittent[:MAX_INTERMITTENT]],
                "signature_count": len(signatures),
                "signatures": signatures[:MAX_SIGNATURES],
                "_last": last_failure,
            })
        elif not any(entry["pass"] for entry in by_commit.values()) and len(fail_commits) >= min_always_fail:
            newest_fail = sorted(fail_rows, key=lambda r: r["ts"], reverse=True)[0]
            always.append({
                "repo": _clip(repo, MAX_REPO_CHARS),
                "test_id": _clip(test_id, MAX_ID_CHARS),
                "name": _clip(sample["name"], MAX_NAME_CHARS),
                "filename": _clip(sample["filename"], MAX_NAME_CHARS),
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
        entry = {"repo": _clip(repo, MAX_REPO_CHARS)}
        entry.update(stats)
        entry["insufficient_evidence"] = insufficient
        entry["always_failing_count"] = len(repo_always)
        repos.append(entry)
    flaky.sort(key=lambda item: (-item["score"], -item["_last"].timestamp()))
    flaky_count = len(flaky)
    flaky = flaky[:top]
    for item in flaky:
        item.pop("_last", None)
    always.sort(key=lambda item: (-item["failed_commits"], item["repo"], item["test_id"]))
    shown_always = always[:MAX_ALWAYS_FAILING]
    return {
        "generated_at": iso(now),
        "owner": _clip(owner, MAX_OWNER_CHARS),
        "window_days": days,
        "since": iso(since),
        "repo_count": len(repos),
        "repos": repos,
        "skipped_repo_count": len(skipped),
        "skipped_repos": [
            {"repo": _clip(s["repo"], MAX_REPO_CHARS), "reason": _clip(s["reason"], MAX_BRANCH_CHARS)}
            for s in skipped[:MAX_SKIPPED]
        ],
        "flaky_count": flaky_count,
        "flaky": flaky,
        "always_failing_count": len(always),
        "always_failing_truncated": len(shown_always) < len(always),
        "always_failing": shown_always,
        "output_truncated": False,
    }


def fit_report(report, render, limit=OUTPUT_LIMIT):
    """Trim the report until render(report) is at most `limit` characters.

    The caps in analyze() and build_report() keep a normal report well inside the limit, and this
    is the final guard for the rest. It trims in a fixed order, always from the end of a list where
    the lowest-ranked entries are, so the highest-scored tests stay:

    1. repos that no listed flaky or always_failing entry belongs to (`repos`)
    2. skipped_repos
    3. always_failing entries
    4. the per-test lists of the flaky entries, cut to one item each (`flaky_details`)
    5. the remaining repos
    6. flaky entries

    A trim sets output_truncated and names each trimmed section once in `trimmed`. The *_count
    fields keep the totals.
    """
    if len(render(report)) <= limit:
        return report
    report["output_truncated"] = True
    trimmed = report["trimmed"] = []

    def fits(section):
        if section not in trimmed:
            trimmed.append(section)
        return len(render(report)) <= limit

    repos = report["repos"]
    listed = set(item["repo"] for item in report["flaky"] + report["always_failing"])
    for index in range(len(repos) - 1, -1, -1):
        if repos[index]["repo"] not in listed:
            del repos[index]
            if fits("repos"):
                return report
    skipped = report["skipped_repos"]
    while skipped:
        skipped.pop()
        if fits("skipped_repos"):
            return report
    always = report["always_failing"]
    while always:
        always.pop()
        report["always_failing_truncated"] = True
        if fits("always_failing"):
            return report
    changed = False
    for item in report["flaky"]:
        for key in ("same_commit_flips", "intermittent", "signatures"):
            if len(item[key]) > 1:
                del item[key][1:]
                changed = True
    if changed and fits("flaky_details"):
        return report
    while repos:
        repos.pop()
        if fits("repos"):
            return report
    while report["flaky"]:
        report["flaky"].pop()
        if fits("flaky"):
            return report
    return report


def json_text(report):
    """Compact JSON, ASCII only (non-ASCII is escaped), so characters and bytes are the same."""
    return json.dumps(report, separators=(",", ":")) + "\n"


def render_report(report, fmt):
    """Fit the report to OUTPUT_LIMIT and render it as `json` or `markdown`."""
    render = render_markdown if fmt == "markdown" else json_text
    return render(fit_report(report, render))


def _cell(value):
    return str(value).replace("|", "\\|").replace("\n", " ")


def render_markdown(report):
    lines = [
        "# Flaky test report: %s" % _cell(report["owner"]),
        "",
        "Window: %d days (since %s), generated %s." % (report["window_days"], report["since"], report["generated_at"]),
        "",
    ]
    if report["output_truncated"]:
        lines += ["Output trimmed to fit %d characters (%s). The counts are totals." % (
            OUTPUT_LIMIT, ", ".join(report["trimmed"])), ""]
    lines += [
        "## Repos (%d of %d)" % (len(report["repos"]), report["repo_count"]),
        "",
        "| Repo | Failures | Commits with failures | Commits checked | Truncated | Always failing | Insufficient evidence |",
        "| -- | -- | -- | -- | -- | -- | -- |",
    ]
    for repo in report["repos"]:
        lines.append("| %s | %d | %d | %d | %s | %d | %d |" % (
            _cell(repo["repo"]), repo["failures_in_window"], repo["commits_with_failures"],
            repo["commits_checked"], "yes" if repo["truncated"] else "no", repo["always_failing_count"],
            repo["insufficient_evidence"]))
    if report["skipped_repos"]:
        lines += ["", "Skipped (%d of %d): %s" % (
            len(report["skipped_repos"]), report["skipped_repo_count"],
            ", ".join("%s (%s)" % (_cell(s["repo"]), _cell(s["reason"])) for s in report["skipped_repos"]))]
    lines += ["", "## Flaky candidates (%d of %d)" % (len(report["flaky"]), report["flaky_count"]), ""]
    if report["flaky"]:
        lines += [
            "| Repo | Test | File | Score | Same-commit flips | Branches | Last failure | Signature |",
            "| -- | -- | -- | -- | -- | -- | -- | -- |",
        ]
        for item in report["flaky"]:
            sig = item["signatures"][0]["signature"] if item["signatures"] else ""
            lines.append("| %s | %s | %s | %d | %d | %d | %s | %s |" % (
                _cell(item["repo"]), _cell(item["name"]), _cell(item["filename"]), item["score"],
                item["same_commit_flip_count"], item["distinct_branches"], item["last_failure"], _cell(sig)))
    else:
        lines.append("None.")
    lines += ["", "## Always failing (%d of %d)" % (len(report["always_failing"]), report["always_failing_count"]), ""]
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


def _progress(stream, text):
    """Write one progress line (a repository name and a count, never a test name or a token)."""
    stream.write(text + "\n")
    flush = getattr(stream, "flush", None)
    if flush:
        flush()


def _valid_name(name):
    """A GitHub-style name: allowed characters only, and not made only of dots ('.' and '..')."""
    return bool(NAME_RE.fullmatch(name)) and name.strip(".") != ""


def _repositories(count):
    return "%d %s" % (count, "repository" if count == 1 else "repositories")


def main(argv=None, env=None, opener=None, out=None, err=None, now=None, sleep=None):
    out = out or sys.stdout
    err = err or sys.stderr
    env = os.environ if env is None else env
    try:
        with contextlib.redirect_stderr(err):
            args = build_parser().parse_args(argv)
    except SystemExit as exit_info:
        return 2 if exit_info.code not in (0, None) else 0
    if not _valid_name(args.owner):
        err.write("usage: --owner may contain only letters, digits, '.', '_' and '-', and not only dots\n")
        return 2
    repos = None
    if args.repos is not None:
        if not LIST_RE.fullmatch(args.repos):
            err.write("usage: --repos may contain only letters, digits, '.', '_', '-' and ','\n")
            return 2
        repos = [r for r in args.repos.split(",") if r]
        if not repos or not all(_valid_name(r) for r in repos):
            err.write("usage: invalid name in --repos\n")
            return 2
    if not MIN_DAYS <= args.days <= MAX_DAYS:
        err.write("usage: --days must be between %d and %d\n" % (MIN_DAYS, MAX_DAYS))
        return 2
    if args.max_commits < 1 or args.min_always_fail < 1 or args.top < 1:
        err.write("usage: --max-commits, --min-always-fail and --top must be at least 1\n")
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
            out.write("auth failed: %s\n" % exc.label)
            return 3
        out.write("auth ok\n")
        return 0
    now = now or datetime.datetime.now(datetime.timezone.utc)
    since = now - datetime.timedelta(days=args.days)
    try:
        skipped = []
        if repos is None:
            # Discovery probes every active repo, and nothing else is printed until it ends.
            _progress(err, "discovering repositories...")
            repos, skipped = discover_repos(client, args.owner, since)
            _progress(err, "found %s" % _repositories(len(repos)))
        results = []
        lines = 0
        for position, repo in enumerate(repos, 1):
            # stderr stays small: a line for each of the first PROGRESS_FIRST repositories, then one
            # for every PROGRESS_EVERY-th, and at most PROGRESS_MAX_LINES lines in all.
            show = (position <= PROGRESS_FIRST or position % PROGRESS_EVERY == 0) and lines < PROGRESS_MAX_LINES
            label = _clip(repo, MAX_PROGRESS_REPO_CHARS)
            try:
                rows, stats = fetch_repo(client, args.owner, repo, since, args.max_commits)
            except ApiError as exc:
                if exc.status == 404:
                    skipped.append({"repo": repo, "reason": "HTTP 404"})
                    if show:
                        _progress(err, "skipped %s: HTTP 404" % label)
                        lines += 1
                    continue
                raise
            if show:
                _progress(err, "scanned %s: %d failures" % (label, stats["failures_in_window"]))
                lines += 1
            flaky, always, insufficient = analyze(repo, rows, args.min_always_fail)
            results.append((repo, stats, flaky, always, insufficient))
        _progress(err, "scanned %s" % _repositories(len(results)))
    except ApiError as exc:
        err.write("error: %s\n" % _clip(exc, MAX_ERROR_CHARS))
        return 3
    report = build_report(args.owner, args.days, since, now, results, skipped, args.top)
    out.write(render_report(report, args.format))
    return 0


if __name__ == "__main__":
    sys.exit(main())
