"""Unit tests for skills/flaky-tests/scripts/flaky_tests.py. Synthetic data only, no network.

Run: /usr/bin/python3 -m unittest discover -s tests -p 'test_*.py'
"""
import datetime
import importlib.util
import io
import json
import os
import unittest
import urllib.error
import urllib.parse

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "skills", "flaky-tests", "scripts", "flaky_tests.py")
_spec = importlib.util.spec_from_file_location("flaky_tests", SCRIPT)
ft = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ft)

FAKE_TOKEN = "fake-token-1234567890"
NOW = datetime.datetime(2026, 12, 1, 12, 0, 0, tzinfo=datetime.timezone.utc)
SUITE = "spec/models/widget_spec.rb"


def ts(days_ago, hours=0):
    moment = NOW - datetime.timedelta(days=days_ago, hours=hours)
    return moment.strftime("%Y-%m-%dT%H:%M:%S.123456Z")


def api_row(test_id, outcome, sha, branch="main", upload=1, days_ago=1, message="boom", name=None):
    return {
        "test_id": test_id,
        "name": name or "Widget " + test_id,
        "computed_name": name or "Widget " + test_id,
        "classname": "Widget",
        "testsuite": SUITE,
        "outcome": outcome,
        "failure_message": message,
        "filename": None,
        "commit_sha": sha,
        "branch": branch,
        "upload_id": upload,
        "timestamp": ts(days_ago),
    }


def parsed(test_id, outcome, sha, branch="main", upload=1, hours_ago=1, message="boom"):
    row = api_row(test_id, outcome, sha, branch, upload, message=message)
    out = ft._normalize(row, "fail" if outcome != "pass" else "pass")
    out["ts"] = NOW - datetime.timedelta(hours=hours_ago)
    return out


class FakeResponse(object):
    def __init__(self, body):
        self._body = json.dumps(body).encode("utf-8")
        self.closed = False

    def read(self):
        return self._body

    def close(self):
        self.closed = True


class FakeApi(object):
    """An opener that answers from a handler(path, query) -> dict, and records the requests."""

    def __init__(self, handler):
        self.handler = handler
        self.requests = []

    def __call__(self, request, timeout=None):
        parts = urllib.parse.urlsplit(request.full_url)
        query = dict(urllib.parse.parse_qsl(parts.query))
        self.requests.append((request.full_url, request.get_header("Authorization"), timeout))
        result = self.handler(parts.path, query)
        if isinstance(result, Exception):
            raise result
        return FakeResponse(result)


def http_error(code, retry_after=None):
    headers = {"Retry-After": retry_after} if retry_after else {}
    return urllib.error.HTTPError("https://api.codecov.io/x", code, "err", headers, None)


def page(rows, next_url=None):
    return {"count": len(rows), "next": next_url, "previous": None, "results": rows}


STATS = {"failures_in_window": 0, "commits_with_failures": 0, "commits_checked": 0, "truncated": False}


class SignatureTests(unittest.TestCase):
    def test_uuid(self):
        self.assertEqual(ft.signature("id 123e4567-e89b-12d3-a456-426614174000 gone"), "id <uuid> gone")

    def test_iso_timestamp(self):
        self.assertEqual(ft.signature("at 2026-11-25T22:48:27.062Z fail"), "at <ts> fail")

    def test_epoch(self):
        self.assertEqual(ft.signature("t=1764110907 and 1764110907123"), "t=<ts> and <ts>")

    def test_hex_forms(self):
        self.assertEqual(ft.signature("ptr 0x7f3a2b and sha abc1234def"), "ptr <hex> and sha <hex>")

    def test_plain_word_is_kept(self):
        self.assertEqual(ft.signature("defaced facade"), "defaced facade")

    def test_class_object(self):
        self.assertEqual(ft.signature("got #<Class:0x000123> here"), "got #<obj> here")

    def test_tmp_paths(self):
        self.assertEqual(ft.signature("open /tmp/d20261201-1/x.log failed"), "open <tmp> failed")
        self.assertEqual(ft.signature("open /var/folders/ab/cd/T/x failed"), "open <tmp> failed")

    def test_digits(self):
        self.assertEqual(ft.signature("expected 3 got 14"), "expected <n> got <n>")

    def test_first_non_empty_line_whitespace_and_cut(self):
        self.assertEqual(ft.signature("\n  \n  first   line \nsecond"), "first line")
        self.assertEqual(len(ft.signature("x" * 500)), 200)
        self.assertEqual(ft.signature(None), "")


class ParseTests(unittest.TestCase):
    def test_parse_variants(self):
        self.assertEqual(ft.parse_ts("2026-11-25T22:48:27Z").second, 27)
        self.assertEqual(ft.parse_ts("2026-11-25T22:48:27.062298Z").microsecond, 62298)
        self.assertEqual(ft.parse_ts("2026-11-25T22:48:27.1234567891+00:00").microsecond, 123456)

    def test_transitions(self):
        self.assertEqual(ft.count_transitions(["fail", "pass", "fail"]), 2)
        self.assertEqual(ft.count_transitions(["fail", "fail", "pass"]), 1)
        self.assertEqual(ft.count_transitions([]), 0)


class AnalyzeTests(unittest.TestCase):
    def test_same_commit_flip_is_flaky(self):
        rows = [parsed("t1", "failure", "aaa", upload=1), parsed("t1", "pass", "aaa", upload=2)]
        flaky, always, insufficient = ft.analyze("<repo>", rows, 3)
        self.assertEqual(len(flaky), 1)
        self.assertEqual(flaky[0]["same_commit_flips"][0]["fail_uploads"], 1)
        self.assertEqual(flaky[0]["same_commit_flips"][0]["pass_uploads"], 1)
        self.assertEqual((always, insufficient), ([], 0))

    def test_fail_pass_fail_on_one_branch_is_flaky(self):
        rows = [
            parsed("t1", "failure", "a", hours_ago=30),
            parsed("t1", "pass", "b", hours_ago=20),
            parsed("t1", "failure", "c", hours_ago=10),
        ]
        flaky, _, insufficient = ft.analyze("<repo>", rows, 3)
        self.assertEqual(len(flaky), 1)
        self.assertEqual(flaky[0]["intermittent"][0]["transitions"], 2)
        self.assertEqual(flaky[0]["intermittent"][0]["first_sha"], "a")
        self.assertEqual(flaky[0]["intermittent"][0]["last_sha"], "c")
        self.assertEqual(insufficient, 0)

    def test_single_change_is_not_flaky(self):
        rows = [
            parsed("t1", "failure", "a", hours_ago=30),
            parsed("t1", "failure", "b", hours_ago=20),
            parsed("t1", "pass", "c", hours_ago=10),
        ]
        flaky, always, insufficient = ft.analyze("<repo>", rows, 3)
        self.assertEqual((flaky, always, insufficient), ([], [], 1))

    def test_changes_across_branches_do_not_combine(self):
        rows = [
            parsed("t1", "failure", "a", branch="x", hours_ago=30),
            parsed("t1", "pass", "b", branch="y", hours_ago=20),
            parsed("t1", "failure", "c", branch="z", hours_ago=10),
        ]
        flaky, _, insufficient = ft.analyze("<repo>", rows, 3)
        self.assertEqual((flaky, insufficient), ([], 1))

    def test_always_failing_at_and_below_threshold(self):
        rows = [parsed("t1", "failure", sha, hours_ago=i + 1) for i, sha in enumerate("abc")]
        _, always, insufficient = ft.analyze("<repo>", rows, 3)
        self.assertEqual(len(always), 1)
        self.assertEqual(always[0]["failed_commits"], 3)
        self.assertEqual(insufficient, 0)
        _, always, insufficient = ft.analyze("<repo>", rows[:2], 3)
        self.assertEqual((always, insufficient), ([], 1))

    def test_one_failure_without_pass_is_insufficient(self):
        flaky, always, insufficient = ft.analyze("<repo>", [parsed("t1", "failure", "a")], 3)
        self.assertEqual((flaky, always, insufficient), ([], [], 1))

    def test_signatures_group_and_count(self):
        rows = [
            parsed("t1", "failure", "a", upload=1, message="expected 1 got 2"),
            parsed("t1", "pass", "a", upload=2),
            parsed("t1", "failure", "b", upload=3, message="expected 5 got 6"),
        ]
        flaky, _, _ = ft.analyze("<repo>", rows, 3)
        sigs = flaky[0]["signatures"]
        self.assertEqual(len(sigs), 1)
        self.assertEqual(sigs[0]["signature"], "expected <n> got <n>")
        self.assertEqual(sigs[0]["count"], 2)

    def test_equal_scores_and_top_limit(self):
        strong = [parsed("strong", "failure", "a", branch="x"), parsed("strong", "pass", "a", branch="x")]
        weak_rows = [
            parsed("weak", "failure", "a", branch="y", hours_ago=30),
            parsed("weak", "pass", "b", branch="y", hours_ago=20),
            parsed("weak", "failure", "c", branch="y", hours_ago=10),
        ]
        flaky_a, _, _ = ft.analyze("<repo>", strong, 3)
        flaky_b, _, _ = ft.analyze("<repo>", weak_rows, 3)
        self.assertEqual(flaky_a[0]["score"], 3)
        self.assertEqual(flaky_b[0]["score"], 3)
        stats = dict(STATS)
        report = ft.build_report("<owner>", 14, NOW - datetime.timedelta(days=14), NOW,
                                 [("<repo>", stats, flaky_b + flaky_a, [], 0)], [], 1)
        self.assertEqual([f["test_id"] for f in report["flaky"]], ["strong"])
        self.assertNotIn("_last", report["flaky"][0])

    def test_higher_score_first(self):
        two_commits = [
            parsed("both", "failure", "a", branch="x"), parsed("both", "pass", "a", branch="x"),
            parsed("both", "failure", "b", branch="x"), parsed("both", "pass", "b", branch="x"),
        ]
        one_commit = [parsed("one", "failure", "a", branch="x", hours_ago=0),
                      parsed("one", "pass", "a", branch="x", hours_ago=0)]
        flaky_a, _, _ = ft.analyze("<repo>", two_commits, 3)
        flaky_b, _, _ = ft.analyze("<repo>", one_commit, 3)
        report = ft.build_report("<owner>", 14, NOW, NOW, [("<repo>", dict(STATS), flaky_b + flaky_a, [], 0)], [], 10)
        self.assertEqual([f["test_id"] for f in report["flaky"]], ["both", "one"])

    def test_tie_breaks_on_newest_failure(self):
        old = [parsed("old", "failure", "a", hours_ago=50), parsed("old", "pass", "a", hours_ago=50)]
        new = [parsed("new", "failure", "b", hours_ago=2), parsed("new", "pass", "b", hours_ago=2)]
        flaky_old, _, _ = ft.analyze("<repo>", old, 3)
        flaky_new, _, _ = ft.analyze("<repo>", new, 3)
        report = ft.build_report("<owner>", 14, NOW, NOW,
                                 [("<repo>", dict(STATS), flaky_old + flaky_new, [], 0)], [], 10)
        self.assertEqual([f["test_id"] for f in report["flaky"]], ["new", "old"])

    def test_always_failing_sorted_by_commits(self):
        always = [
            {"repo": "<r>", "test_id": "a", "failed_commits": 3},
            {"repo": "<r>", "test_id": "b", "failed_commits": 5},
        ]
        report = ft.build_report("<owner>", 14, NOW, NOW, [("<r>", dict(STATS), [], always, 0)], [], 10)
        self.assertEqual([a["test_id"] for a in report["always_failing"]], ["b", "a"])


class ClientTests(unittest.TestCase):
    def make(self, handler):
        api = FakeApi(handler)
        return api, ft.Client(FAKE_TOKEN, opener=api, sleep=lambda s: None)

    def test_sends_bearer_token_and_timeout(self):
        api, client = self.make(lambda path, query: page([]))
        client.get_json("https://api.codecov.io/api/v2/github/o/repos/")
        self.assertEqual(api.requests[0][1], "Bearer " + FAKE_TOKEN)
        self.assertEqual(api.requests[0][2], ft.REQUEST_TIMEOUT)

    def test_foreign_next_url_is_refused_without_a_request(self):
        for bad in (
            "https://evil.example.com/api/v2/x",
            "https://api.codecov.io.evil.example.com/x",
            "https://api.codecov.io:8443/x",
            "ftp://api.codecov.io/x",
        ):
            api, client = self.make(lambda path, query: page([]))
            with self.assertRaises(ft.ApiError):
                client.get_json(bad)
            self.assertEqual(api.requests, [], bad)

    def test_pages_refuses_foreign_next(self):
        first = page([api_row("t", "failure", "a")], next_url="https://evil.example.com/x?page=2")
        api, client = self.make(lambda path, query: first)
        with self.assertRaises(ft.ApiError):
            list(client.pages("/api/v2/github/o/repos/r/test-analytics/", {"outcome": "failure"}))
        self.assertEqual(len(api.requests), 1)

    def test_http_next_is_upgraded_to_https(self):
        def handler(path, query):
            if query.get("page") == "2":
                return page([api_row("t2", "failure", "b")])
            return page([api_row("t1", "failure", "a")],
                        next_url="http://api.codecov.io/api/v2/github/o/repos/r/test-analytics/?page=2")

        api, client = self.make(handler)
        rows = list(client.pages("/api/v2/github/o/repos/r/test-analytics/", {"outcome": "failure"}))
        self.assertEqual(len(rows), 2)
        self.assertTrue(api.requests[1][0].startswith("https://"))

    def test_retries_429_then_succeeds(self):
        calls = {"n": 0}
        sleeps = []

        def handler(path, query):
            calls["n"] += 1
            return http_error(429, retry_after="2") if calls["n"] < 3 else page([])

        client = ft.Client(FAKE_TOKEN, opener=FakeApi(handler), sleep=sleeps.append)
        self.assertEqual(client.get_json("https://api.codecov.io/x")["count"], 0)
        self.assertEqual(calls["n"], 3)
        self.assertEqual(sleeps, [2, 2])

    def test_retries_5xx_with_backoff_and_gives_up(self):
        sleeps = []
        api = FakeApi(lambda path, query: http_error(503))
        client = ft.Client(FAKE_TOKEN, opener=api, sleep=sleeps.append)
        with self.assertRaises(ft.ApiError) as ctx:
            client.get_json("https://api.codecov.io/x")
        self.assertEqual(ctx.exception.status, 503)
        self.assertEqual(len(api.requests), ft.MAX_RETRIES + 1)
        self.assertEqual(sleeps, [2, 4, 8])

    def test_client_error_is_not_retried(self):
        api, client = self.make(lambda path, query: http_error(404))
        with self.assertRaises(ft.ApiError) as ctx:
            client.get_json("https://api.codecov.io/x?token=secret")
        self.assertEqual(len(api.requests), 1)
        self.assertNotIn("secret", str(ctx.exception))

    def test_network_and_json_errors(self):
        _, client = self.make(lambda p, q: urllib.error.URLError("down"))
        with self.assertRaises(ft.ApiError):
            client.get_json("https://api.codecov.io/x")

        class Bad(object):
            def read(self):
                return b"not json"

        client = ft.Client(FAKE_TOKEN, opener=lambda request, timeout=None: Bad(), sleep=lambda s: None)
        with self.assertRaises(ft.ApiError):
            client.get_json("https://api.codecov.io/x")

    def test_pagination_stops_at_window_start(self):
        pages = {
            "1": page([api_row("t", "failure", "a", days_ago=1), api_row("t", "failure", "b", days_ago=20)],
                      next_url="https://api.codecov.io/api/v2/github/o/repos/r/test-analytics/?page=2"),
            "2": page([api_row("t", "failure", "c", days_ago=30)]),
        }
        api, client = self.make(lambda path, query: pages[query.get("page", "1")])
        since = NOW - datetime.timedelta(days=14)
        rows = list(client.pages("/api/v2/github/o/repos/r/test-analytics/", {"outcome": "failure"}, since=since))
        self.assertEqual([r["commit_sha"] for r in rows], ["a"])
        self.assertEqual(len(api.requests), 1)


def analytics_handler(failures, passes, repos=None):
    """failures: outcome -> rows. passes: sha -> rows. repos: names returned for discovery."""

    def handler(path, query):
        if path.endswith("/test-analytics/"):
            if query.get("outcome") == "pass":
                return page(passes.get(query["commit_sha"], []))
            rows = failures.get(query.get("outcome"), [])
            if query.get("page_size") == "1":
                return {"count": len(rows), "next": None, "previous": None, "results": rows[:1]}
            return page(rows)
        return page([{"name": n} for n in (repos or [])])

    return handler


class FetchTests(unittest.TestCase):
    since = NOW - datetime.timedelta(days=14)

    def test_fetch_repo_collects_failures_and_matching_passes(self):
        failures = {
            "failure": [api_row("t1", "failure", "aaa", upload=1, days_ago=1)],
            "error": [api_row("t2", "error", "aaa", upload=1, days_ago=2)],
        }
        passes = {"aaa": [api_row("t1", "pass", "aaa", upload=2), api_row("other", "pass", "aaa", upload=2)]}
        client = ft.Client(FAKE_TOKEN, opener=FakeApi(analytics_handler(failures, passes)), sleep=lambda s: None)
        rows, stats = ft.fetch_repo(client, "o", "r", self.since, 100)
        self.assertEqual(sorted((r["test_id"], r["outcome"]) for r in rows),
                         [("t1", "fail"), ("t1", "pass"), ("t2", "fail")])
        self.assertEqual(stats, {"failures_in_window": 2, "commits_with_failures": 1,
                                 "commits_checked": 1, "truncated": False})

    def test_max_commits_truncates_to_newest(self):
        failures = {"failure": [
            api_row("t1", "failure", "new", days_ago=1),
            api_row("t1", "failure", "mid", days_ago=2),
            api_row("t1", "failure", "old", days_ago=3),
        ]}
        api = FakeApi(analytics_handler(failures, {}))
        client = ft.Client(FAKE_TOKEN, opener=api, sleep=lambda s: None)
        rows, stats = ft.fetch_repo(client, "o", "r", self.since, 2)
        self.assertTrue(stats["truncated"])
        self.assertEqual(stats["commits_checked"], 2)
        self.assertEqual(sorted(r["commit_sha"] for r in rows), ["mid", "new"])
        pass_requests = [u for u, _, _ in api.requests if "outcome=pass" in u]
        self.assertEqual(len(pass_requests), 2)

    def test_discover_repos_filters_by_window_and_skips_404(self):
        def handler(path, query):
            if path.endswith("/repos/"):
                return page([{"name": "quiet"}, {"name": "busy"}, {"name": "stale"}, {"name": "gone"}])
            if "/gone/" in path:
                return http_error(404)
            if "/busy/" in path:
                return {"count": 5, "results": [api_row("t", "failure", "a", days_ago=1)]}
            if "/stale/" in path:
                return {"count": 5, "results": [api_row("t", "failure", "a", days_ago=40)]}
            return {"count": 0, "results": []}

        client = ft.Client(FAKE_TOKEN, opener=FakeApi(handler), sleep=lambda s: None)
        repos, skipped = ft.discover_repos(client, "o", self.since)
        self.assertEqual(repos, ["busy"])
        self.assertEqual(skipped, [{"repo": "gone", "reason": "HTTP 404"}])

    def test_discover_repos_propagates_other_errors(self):
        def handler(path, query):
            if path.endswith("/repos/"):
                return page([{"name": "a"}])
            return http_error(403)

        client = ft.Client(FAKE_TOKEN, opener=FakeApi(handler), sleep=lambda s: None)
        with self.assertRaises(ft.ApiError):
            ft.discover_repos(client, "o", self.since)


class MainTests(unittest.TestCase):
    def run_main(self, argv, env=None, handler=None):
        out, err = io.StringIO(), io.StringIO()
        api = FakeApi(handler or (lambda path, query: page([])))
        env = {"CODECOV_API_TOKEN": FAKE_TOKEN} if env is None else env
        code = ft.main(argv, env=env, opener=api, out=out, err=err, now=NOW, sleep=lambda s: None)
        return code, out.getvalue(), err.getvalue(), api

    def test_missing_token_exits_2_and_never_prints_a_token(self):
        code, out, err, api = self.run_main(["--owner", "o"], env={})
        self.assertEqual(code, 2)
        self.assertIn("CODECOV_API_TOKEN", err)
        self.assertNotIn(FAKE_TOKEN, out + err)
        self.assertEqual(api.requests, [])

    def test_token_never_printed_on_api_error(self):
        code, out, err, _ = self.run_main(["--owner", "o", "--repos", "r"], handler=lambda p, q: http_error(500))
        self.assertEqual(code, 3)
        self.assertIn("HTTP 500", err)
        self.assertNotIn(FAKE_TOKEN, out + err)

    def test_usage_errors_exit_2(self):
        for argv in (
            [],
            ["--owner", "o", "--bogus"],
            ["--owner", "bad owner"],
            ["--owner", "o", "--repos", "../x/y"],
            ["--owner", "o", "--repos", "a;b"],
            ["--owner", "o", "--repos", ","],
            ["--owner", "o", "--days", "0"],
            ["--owner", "o", "--format", "xml"],
        ):
            code, _, _, api = self.run_main(argv)
            self.assertEqual(code, 2, argv)
            self.assertEqual(api.requests, [], argv)

    def test_check_auth_ok_and_failed(self):
        code, out, _, api = self.run_main(["--owner", "o", "--check-auth"])
        self.assertEqual((code, out), (0, "auth ok\n"))
        self.assertIn("page_size=1", api.requests[0][0])
        code, out, _, _ = self.run_main(["--owner", "o", "--check-auth"], handler=lambda p, q: http_error(401))
        self.assertEqual((code, out), (3, "auth failed: HTTP 401\n"))
        self.assertNotIn(FAKE_TOKEN, out)

    def test_nothing_found_is_success_with_json_shape(self):
        code, out, _, _ = self.run_main(["--owner", "o", "--repos", "r", "--days", "7"])
        self.assertEqual(code, 0)
        report = json.loads(out)
        self.assertEqual(sorted(report), sorted(
            ["generated_at", "owner", "window_days", "since", "repos", "skipped_repos", "flaky", "always_failing"]))
        self.assertEqual(report["window_days"], 7)
        self.assertEqual(report["repos"][0]["repo"], "r")
        self.assertEqual(sorted(report["repos"][0]), sorted(
            ["repo", "failures_in_window", "commits_with_failures", "commits_checked", "truncated",
             "insufficient_evidence"]))

    def test_end_to_end_json_and_markdown(self):
        failures = {"failure": [api_row("t1", "failure", "aaa", upload=1, days_ago=1, message="expected 1 got 2")]}
        passes = {"aaa": [api_row("t1", "pass", "aaa", upload=2)]}
        handler = analytics_handler(failures, passes)
        code, out, _, _ = self.run_main(["--owner", "o", "--repos", "r"], handler=handler)
        self.assertEqual(code, 0)
        flaky = json.loads(out)["flaky"][0]
        self.assertEqual(sorted(flaky), sorted([
            "repo", "test_id", "name", "classname", "filename", "testsuites", "score", "distinct_commits",
            "distinct_branches", "last_failure", "same_commit_flips", "intermittent", "signatures"]))
        self.assertEqual(sorted(flaky["same_commit_flips"][0]),
                         ["branch", "commit_sha", "fail_uploads", "pass_uploads"])
        self.assertEqual(flaky["filename"], SUITE)
        code, out, _, _ = self.run_main(
            ["--owner", "o", "--repos", "r", "--format", "markdown"], handler=handler)
        self.assertEqual(code, 0)
        self.assertIn("## Flaky candidates", out)
        self.assertIn("expected <n> got <n>", out)
        self.assertIn("## Always failing", out)

    def test_discovery_skipped_and_always_failing_in_markdown(self):
        def handler(path, query):
            if path.endswith("/repos/"):
                return page([{"name": "busy"}, {"name": "gone"}])
            if "/gone/" in path:
                return http_error(404)
            rows = [api_row("t1", "failure", sha, days_ago=i + 1) for i, sha in enumerate("abc")]
            if query.get("outcome") == "pass":
                return page([])
            if query.get("page_size") == "1":
                return {"count": 3, "results": rows[:1]}
            return page(rows if query.get("outcome") == "failure" else [])

        code, out, _, _ = self.run_main(["--owner", "o", "--format", "markdown"], handler=handler)
        self.assertEqual(code, 0)
        self.assertIn("Skipped: gone (HTTP 404)", out)
        self.assertIn("| busy |", out)
        self.assertIn("Widget t1", out)

    def test_repo_404_is_skipped(self):
        code, out, _, _ = self.run_main(["--owner", "o", "--repos", "r"], handler=lambda p, q: http_error(404))
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["skipped_repos"], [{"repo": "r", "reason": "HTTP 404"}])

    def test_markdown_escapes_pipes_and_renders_empty_sections(self):
        report = {
            "owner": "o", "window_days": 1, "since": "s", "generated_at": "g",
            "repos": [], "skipped_repos": [], "flaky": [], "always_failing": [],
        }
        text = ft.render_markdown(report)
        self.assertEqual(text.count("None."), 2)
        self.assertEqual(ft._cell("a|b\nc"), "a\\|b c")


if __name__ == "__main__":
    unittest.main()
