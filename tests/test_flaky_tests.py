"""Unit tests for skills/flaky-tests/scripts/flaky_tests.py. Synthetic data only, no network.

Run: /usr/bin/python3 -m unittest discover -s tests -p 'test_*.py'
"""
import copy
import datetime
import email.message
import http.client
import importlib.util
import io
import json
import os
import socket
import time
import traceback
import unittest
import unittest.mock
import urllib.error
import urllib.parse
import urllib.request
import urllib.response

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


def http_error(code, retry_after=None, body=None):
    headers = {"Retry-After": retry_after} if retry_after else {}
    # Give the error a body, as a real response has. Without one, Python 3.9 raises KeyError from close().
    return urllib.error.HTTPError("https://api.codecov.io/x", code, "err", headers, body or io.BytesIO(b""))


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

    def test_url_userinfo_is_redacted(self):
        self.assertEqual(
            ft.signature("connect postgres://svc:p@ss@db.example.com:5432/app failed"),
            "connect postgres://<cred>@db.example.com:<n>/app failed",
        )
        self.assertEqual(ft.signature("GET https://svc@example.com/x"), "GET https://<cred>@example.com/x")
        self.assertEqual(ft.signature("GET https://example.com:8080/x"), "GET https://example.com:<n>/x")

    def test_email_is_redacted(self):
        self.assertEqual(ft.signature("sent to first.last+x@example.co.uk twice"), "sent to <email> twice")

    def test_token_like_runs_are_redacted(self):
        self.assertEqual(ft.signature("key AbCdEf0123456789AbCdEf0123456789 end"), "key <token> end")
        # A base64 run that ends in "==", built at runtime from pieces of fewer than 24 characters:
        # the decoded text is not a credential, and no source line looks like a key to a scanner.
        blob = "c3ludGhldGljIGZpeHR1" + "cmUgYnl0ZXMgMDEyMzQ1Njc4OSB6eg=="
        self.assertEqual(ft.signature("blob " + blob + " ok"), "blob <token> ok")
        self.assertEqual(ft.signature("tok ghp_abcdefghij0123456789abcdef"), "tok <token>")

    def test_long_words_and_paths_without_digits_are_kept(self):
        self.assertEqual(ft.signature("in ExtraordinarilyLongControllerNameSpec"), "in ExtraordinarilyLongControllerNameSpec")
        self.assertEqual(ft.signature("see spec/models/widget_spec.rb"), "see spec/models/widget_spec.rb")

    def test_first_non_empty_line_whitespace_and_cut(self):
        self.assertEqual(ft.signature("\n  \n  first   line \nsecond"), "first line")
        self.assertEqual(len(ft.signature("x" * 500)), 200)
        self.assertEqual(ft.signature(None), "")

    def test_long_lines_take_linear_time(self):
        # Without the input cut and the email lookbehind, these take quadratic time (minutes).
        for label, line in (
            ("a run of one letter", "a" * 200000),
            ("an alphanumeric run", ("Ab1" * 70000)[:200000]),
            ("a run of scheme characters", "http" * 50000),
            ("email characters then an at sign", "a" * 200000 + "@"),
        ):
            started = time.monotonic()
            result = ft.signature(line)
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 2.0, label)
            self.assertLessEqual(len(result), 200, label)

    def test_redaction_still_works_before_the_input_cut(self):
        line = "login for first.last@example.com at postgres://svc:pw@db.example.com/app " + "z" * 5000
        self.assertEqual(ft.signature(line), "login for <email> at postgres://<cred>@db.example.com/app")

    def test_email_after_a_longer_local_part_is_one_match(self):
        self.assertEqual(ft.signature("to a.b+c@example.com, d@example.org"), "to <email>, <email>")
        self.assertEqual(ft.signature("mailto:someone@example.com"), "mailto:<email>")

    def test_a_token_cut_by_the_input_limit_is_dropped(self):
        uuid = "123e4567-e89b-12d3-a456-426614174000"
        # 26 UUIDs and 18 spaces fill 980 characters. A 40-character word then starts at 980 and the
        # cut at 1000 would leave its first 20 characters, too short for the token rule.
        line = (uuid + " ") * 26 + " " * 18 + "SECRETFRAGMENT" + "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        self.assertEqual(len(line.split()[-1]), 40)
        result = ft.signature(line)
        self.assertNotIn("SECRET", result)
        self.assertEqual(result, " ".join(["<uuid>"] * 26))

    def test_a_cut_without_whitespace_drops_the_trailing_run_after_the_last_delimiter(self):
        # 980 characters of "A1" repeated, then a URL whose credential is cut before the "@".
        line = "A1" * 490 + ",postgres://svc:pass" + "@db.example.com/app"
        self.assertEqual(line.index("@"), ft.SIGNATURE_INPUT_CHARS)
        result = ft.signature(line)
        self.assertEqual(result, "<token>,")
        for fragment in ("postgres", "svc", "pass", "@"):
            self.assertNotIn(fragment, result)

    def test_a_cut_without_whitespace_or_delimiter_becomes_a_placeholder(self):
        self.assertEqual(ft.signature("A1" * 600), "<long line>")
        self.assertEqual(ft.signature("x" * 1500), "<long line>")

    def test_a_cut_without_whitespace_that_ends_on_a_delimiter_keeps_the_head(self):
        line = "A1" * 499 + "z," + "tail-after-the-cut" * 5
        self.assertEqual(line[ft.SIGNATURE_INPUT_CHARS - 1], ",")
        self.assertEqual(ft.signature(line), "<token>,")

    def test_the_email_rule_has_a_lookbehind_and_takes_linear_time_on_its_own(self):
        # The input cut hides the rule's cost, so this runs the rule directly. Without the lookbehind
        # a 60,000-character run takes several seconds, with it a few milliseconds.
        rule = next(pattern for pattern, replacement in ft._SIGNATURE_RULES if replacement == "<email>")
        self.assertTrue(rule.pattern.startswith("(?<![A-Za-z0-9._%+-])"))
        run = "a" * 60000 + "@"
        started = time.monotonic()
        self.assertEqual(rule.sub("<email>", run), run)
        self.assertLess(time.monotonic() - started, 1.0)

    def test_a_cut_at_whitespace_keeps_the_last_token(self):
        units = "123e4567-e89b-12d3-a456-426614174000 " * 27  # 999 characters, the last one a space
        # The next character is also whitespace: the cut falls between tokens, so none is dropped.
        self.assertTrue(ft.signature(units + "a b").endswith("<uuid> a"))
        # The cut keeps a trailing space and the next token starts after it: nothing is dropped.
        self.assertEqual(ft.signature(units[:-1] + "  tail9"), " ".join(["<uuid>"] * 27))

    def test_secret_keywords_with_a_value_are_redacted(self):
        self.assertEqual(ft.signature("login failed password=hunter2 for user"), "login failed <secret> for user")
        self.assertEqual(ft.signature("sent token: abc.def now"), "sent <secret> now")
        self.assertEqual(ft.signature("API_KEY = zzz"), "<secret>")
        self.assertEqual(ft.signature("db pwd=x1 and passwd: y2"), "db <secret> and <secret>")
        self.assertEqual(ft.signature("Authorization: Bearer abc.def-123 rejected"), "<secret> rejected")
        self.assertEqual(ft.signature("sent bearer abc.def-123 rejected"), "sent <secret> rejected")
        self.assertIn("<secret>", ft.signature('{"password": "x1"} bad'))
        self.assertNotIn("x1", ft.signature('{"password": "x1"} bad'))

    def test_secret_keywords_after_an_underscore_and_other_forms_are_redacted(self):
        self.assertEqual(ft.signature("env DB_PASSWORD=x1 set"), "env DB_<secret> set")
        self.assertEqual(ft.signature("client_secret: x1 bad"), "client_<secret> bad")
        self.assertEqual(ft.signature("access_token=x1 bad"), "access_<secret> bad")
        self.assertEqual(ft.signature("X_API_KEY=x1"), "X_<secret>")
        self.assertEqual(ft.signature('got {"password" => "x1"} here'), 'got {"<secret> here')
        self.assertEqual(ft.signature("auth failed secret:x1"), "auth failed <secret>")

    def test_authorization_headers_are_redacted(self):
        self.assertEqual(ft.signature("Authorization: Basic abc"), "<secret>")
        self.assertEqual(ft.signature("sent authorization=Basic abc and more"), "sent <secret> and more")
        self.assertEqual(ft.signature("Proxy-Authorization: Basic abc def"), "<secret> def")
        self.assertEqual(ft.signature('{"Authorization": "x1"} bad'), '{"<secret>')

    def test_secret_words_without_a_value_keep_their_text(self):
        for text in ("token expired", "Password can't be blank", "secret missing", "invalid api key",
                     "cwd is /home/pwd/x", "tokens differ", "mytoken: expired", "secretary=bob",
                     "token_type missing", "Authorization required", "authorization failed"):
            self.assertEqual(ft.signature(text), text)

    def test_the_keyword_rules_take_linear_time(self):
        for label, line in (
            ("many keywords", "password " * 110),
            ("a keyword then spaces", "token" + " " * 990),
            ("a keyword then separators", "secret:" + ":" * 990),
            ("many authorization words", "authorization " * 70),
        ):
            started = time.monotonic()
            ft.signature(line)
            self.assertLess(time.monotonic() - started, 1.0, label)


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
        self.assertEqual(sorted(sigs[0]), ["count", "signature"])

    def test_raw_failure_text_is_not_in_the_result(self):
        rows = [
            parsed("t1", "failure", "a", upload=1, message="login failed for someone@example.com"),
            parsed("t1", "pass", "a", upload=2),
        ]
        flaky, _, _ = ft.analyze("<repo>", rows, 3)
        self.assertNotIn("someone@example.com", json.dumps(flaky, default=str))
        self.assertEqual(flaky[0]["signatures"][0]["signature"], "login failed for <email>")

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

    def test_http_errors_are_closed_whether_or_not_they_are_retried(self):
        # An HTTPError is also the open response, so the client must release it. An unclosed one
        # shows up as a ResourceWarning when it is garbage collected, in whatever test runs then.
        bodies = []

        def handler(path, query):
            bodies.append(io.BytesIO(b""))
            return http_error(429 if len(bodies) < 3 else 404, body=bodies[-1])

        client = ft.Client(FAKE_TOKEN, opener=FakeApi(handler), sleep=lambda s: None)
        with self.assertRaises(ft.ApiError):
            client.get_json("https://api.codecov.io/x")
        self.assertEqual(len(bodies), 3)  # two retried 429s, then a 404 that is not retried
        self.assertEqual([body.closed for body in bodies], [True, True, True])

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

    def test_api_errors_do_not_chain_the_original_exception(self):
        class Bad(object):
            def read(self):
                return b"not json"

        cases = (
            lambda request, timeout=None: (_ for _ in ()).throw(http_error(404)),
            lambda request, timeout=None: (_ for _ in ()).throw(urllib.error.URLError("down")),
            lambda request, timeout=None: (_ for _ in ()).throw(ValueError("Invalid header value b'Bearer x'")),
            lambda request, timeout=None: Bad(),
        )
        for opener in cases:
            client = ft.Client(FAKE_TOKEN, opener=opener, sleep=lambda s: None)
            with self.assertRaises(ft.ApiError) as ctx:
                client.get_json("https://api.codecov.io/x")
            self.assertIsNone(ctx.exception.__cause__)
            self.assertTrue(ctx.exception.__suppress_context__)

    def test_a_rejected_header_value_never_shows_the_token(self):
        secret = FAKE_TOKEN + "\nX-Injected: 1"
        calls = []

        def opener(request, timeout=None):
            calls.append(request)
            raise ValueError("Invalid header value %r" % ("Bearer " + secret,))

        client = ft.Client(secret, opener=opener, sleep=lambda s: None)
        with self.assertRaises(ft.ApiError) as ctx:
            client.get_json("https://api.codecov.io/x")
        error = ctx.exception
        shown = str(error) + "".join(traceback.format_exception(type(error), error, error.__traceback__))
        self.assertNotIn(FAKE_TOKEN, shown)
        self.assertIn("CODECOV_API_TOKEN", str(error))
        self.assertNotIn("invalid JSON", str(error))
        self.assertEqual(len(calls), 1)  # not retried

    def test_http_client_rejects_a_token_with_a_newline_before_any_connection(self):
        client = ft.Client("zq9unique\nrest")
        with self.assertRaises(ft.ApiError) as ctx:
            client.get_json("https://api.codecov.io/x")
        error = ctx.exception
        shown = str(error) + "".join(traceback.format_exception(type(error), error, error.__traceback__))
        self.assertNotIn("zq9unique", shown)
        self.assertIn("CODECOV_API_TOKEN", str(error))

    def test_raw_network_errors_are_retried_then_become_api_errors(self):
        for error in (socket.timeout("timed out"), ConnectionResetError("reset"),
                      http.client.IncompleteRead(b"x"), http.client.RemoteDisconnected("gone")):
            sleeps = []
            api = FakeApi(lambda path, query, error=error: error)
            client = ft.Client(FAKE_TOKEN, opener=api, sleep=sleeps.append)
            with self.assertRaises(ft.ApiError) as ctx:
                client.get_json("https://api.codecov.io/x")
            self.assertEqual(ctx.exception.status, "network error")
            self.assertEqual(ctx.exception.label, "network error")
            self.assertEqual(len(api.requests), ft.MAX_RETRIES + 1, repr(error))
            self.assertEqual(sleeps, [2, 4, 8])

    def test_network_error_then_success(self):
        calls = {"n": 0}

        def handler(path, query):
            calls["n"] += 1
            return socket.timeout("timed out") if calls["n"] == 1 else page([])

        client = ft.Client(FAKE_TOKEN, opener=FakeApi(handler), sleep=lambda s: None)
        self.assertEqual(client.get_json("https://api.codecov.io/x")["count"], 0)
        self.assertEqual(calls["n"], 2)

    def test_error_while_reading_the_body_is_a_network_error(self):
        class Broken(object):
            def read(self):
                raise http.client.IncompleteRead(b"par")

        client = ft.Client(FAKE_TOKEN, opener=lambda request, timeout=None: Broken(), sleep=lambda s: None)
        with self.assertRaises(ft.ApiError) as ctx:
            client.get_json("https://api.codecov.io/x")
        self.assertEqual(ctx.exception.status, "network error")

    def test_malformed_url_is_refused_without_a_request(self):
        for bad in ("https://api.codecov.io:abc/x", "https://api.codecov.io:99999/x", "http://[api.codecov.io/x"):
            api, client = self.make(lambda path, query: page([]))
            with self.assertRaises(ft.ApiError) as ctx:
                client.get_json(bad)
            self.assertIn("refused", str(ctx.exception), bad)
            self.assertEqual(api.requests, [], bad)

    def test_malformed_next_port_ends_the_run_with_exit_3(self):
        first = page([api_row("t", "failure", "a")], next_url="https://api.codecov.io:abc/x?page=2")
        out, err = io.StringIO(), io.StringIO()
        api = FakeApi(lambda path, query: first)
        code = ft.main(["--owner", "o", "--repos", "r"], env={"CODECOV_API_TOKEN": FAKE_TOKEN}, opener=api,
                       out=out, err=err, now=NOW, sleep=lambda s: None)
        self.assertEqual(code, 3)
        self.assertIn("refused", err.getvalue())
        self.assertNotIn(FAKE_TOKEN, out.getvalue() + err.getvalue())

    def test_page_limit_raises_api_error(self):
        def handler(path, query):
            return page([api_row("t", "failure", "a")],
                        next_url="https://api.codecov.io/api/v2/github/o/repos/r/test-analytics/?page=9")

        api, client = self.make(handler)
        with unittest.mock.patch.object(ft, "MAX_PAGES", 3):
            with self.assertRaises(ft.ApiError) as ctx:
                list(client.pages("/api/v2/github/o/repos/r/test-analytics/", {"outcome": "failure"}))
        self.assertEqual(len(api.requests), 3)
        self.assertIn("page limit of 3 exceeded", str(ctx.exception))

    def test_redirect_handler_declines_to_redirect(self):
        handler = ft.NoRedirect()
        request = urllib.request.Request("https://api.codecov.io/x", headers={"Authorization": "Bearer t"})
        self.assertIsNone(handler.redirect_request(request, None, 302, "Found", {}, "https://evil.example.com/x"))

    def test_redirect_is_not_followed_and_the_token_is_sent_once(self):
        seen = []

        class FakeHttps(urllib.request.HTTPSHandler):
            def https_open(self, req):
                seen.append((req.full_url, req.get_header("Authorization")))
                headers = email.message.Message()
                headers["Location"] = "http://evil.example.com/steal"
                response = urllib.response.addinfourl(io.BytesIO(b""), headers, req.full_url, code=302)
                response.msg = "Found"
                return response

        real = urllib.request.build_opener(ft.NoRedirect(), FakeHttps())
        client = ft.Client(FAKE_TOKEN, sleep=lambda s: None)
        client._opener = real.open
        with self.assertRaises(ft.ApiError) as ctx:
            client.get_json("https://api.codecov.io/x")
        self.assertEqual(ctx.exception.status, 302)
        self.assertEqual(seen, [("https://api.codecov.io/x", "Bearer " + FAKE_TOKEN)])

    def test_default_opener_does_not_follow_redirects(self):
        client = ft.Client(FAKE_TOKEN)
        handlers = [type(h) for h in client._opener.__self__.handlers]
        self.assertIn(ft.NoRedirect, handlers)
        self.assertNotIn(urllib.request.HTTPRedirectHandler, handlers)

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

    def test_discovery_lists_only_active_repos(self):
        api = FakeApi(lambda path, query: page([]))
        client = ft.Client(FAKE_TOKEN, opener=api, sleep=lambda s: None)
        ft.discover_repos(client, "o", self.since)
        self.assertIn("active=true", api.requests[0][0])
        self.assertIn("/repos/", api.requests[0][0])

    def test_discovery_includes_repos_with_only_error_rows(self):
        def handler(path, query):
            if path.endswith("/repos/"):
                return page([{"name": "errs"}, {"name": "clean"}])
            if "/errs/" in path and query.get("outcome") == "error":
                return {"count": 2, "results": [api_row("t", "error", "a", days_ago=1)]}
            return {"count": 0, "results": []}

        api = FakeApi(handler)
        client = ft.Client(FAKE_TOKEN, opener=api, sleep=lambda s: None)
        repos, skipped = ft.discover_repos(client, "o", self.since)
        self.assertEqual((repos, skipped), (["errs"], []))
        probes = [u for u, _, _ in api.requests if "page_size=1" in u and "/test-analytics/" in u]
        self.assertEqual(len(probes), 4)  # two outcomes for each repo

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
            ["--owner", "o", "--repos", ""],
            ["--owner", "o", "--days", "0"],
            ["--owner", "o", "--days", "91"],
            ["--owner", "o", "--days", "999999999"],
            ["--owner", "o", "--format", "xml"],
            # Names made only of dots, and a trailing newline (`$` would accept it).
            ["--owner", ".."],
            ["--owner", "."],
            ["--owner", "o\n"],
            ["--owner", "o", "--repos", ".."],
            ["--owner", "o", "--repos", "a,..,b"],
            ["--owner", "o", "--repos", "..."],
            ["--owner", "o", "--repos", "a\n"],
            ["--owner", "o", "--repos", "a,b\n"],
        ):
            code, _, _, api = self.run_main(argv)
            self.assertEqual(code, 2, argv)
            self.assertEqual(api.requests, [], argv)

    def test_dotted_names_that_are_not_only_dots_are_accepted(self):
        code, out, _, _ = self.run_main(["--owner", "my.org", "--repos", ".github,a..b,x.y"])
        self.assertEqual(code, 0)
        self.assertEqual([r["repo"] for r in json.loads(out)["repos"]], [".github", "a..b", "x.y"])

    def test_progress_lines_are_pluralized(self):
        _, _, err, _ = self.run_main(["--owner", "o", "--repos", "a,b"])
        self.assertEqual(err.splitlines(), ["scanned a: 0 failures", "scanned b: 0 failures", "scanned 2 repositories"])
        _, _, err, _ = self.run_main(["--owner", "o"])
        self.assertEqual(err.splitlines(), ["discovering repositories...", "found 0 repositories", "scanned 0 repositories"])

    def test_stderr_stays_small_and_the_report_stays_valid_for_many_repositories(self):
        names = ["repo-%03d-%s" % (n, "r" * 90) for n in range(300)]
        rows = [api_row("t1", "failure", "aaa", days_ago=1), api_row("t1", "failure", "bbb", days_ago=2),
                api_row("t1", "failure", "ccc", days_ago=3)]
        passes = {"aaa": [api_row("t1", "pass", "aaa", upload=2)]}
        analytics = analytics_handler({"failure": rows}, passes)

        def handler(path, query):
            if path.endswith("/repos/"):
                return page([{"name": n} for n in names])
            return analytics(path, query)

        code, out, err, _ = self.run_main(["--owner", "o"], handler=handler)
        self.assertEqual(code, 0)
        self.assertLess(len(out) + len(err), 28000)
        self.assertLessEqual(len(out), ft.OUTPUT_LIMIT)
        self.assertLess(len(err), 5000)
        data = json.loads(out)
        self.assertEqual(data["repo_count"], 300)
        self.assertIs(data["output_truncated"], True)  # 300 long repo names do not fit the report
        lines = err.splitlines()
        self.assertEqual(lines[:2], ["discovering repositories...", "found 300 repositories"])
        self.assertEqual(lines[-1], "scanned 300 repositories")
        progress = [line for line in lines if line.startswith("scanned ") and line.endswith(" failures")]
        # The first 40 repositories, then every 25th (50, 75, ... 300).
        self.assertEqual(len(progress), 40 + len(range(50, 301, 25)))
        self.assertEqual(progress[0], "scanned %s: 3 failures" % names[0][:40])
        self.assertEqual(progress[40], "scanned %s: 3 failures" % names[49][:40])
        self.assertEqual(progress[-1], "scanned %s: 3 failures" % names[299][:40])
        self.assertTrue(all(len(line) <= 70 for line in lines))
        self.assertNotIn(names[0], err)

    def test_progress_lines_stop_at_the_line_cap(self):
        names = ["r%04d" % n for n in range(1000)]
        code, _, err, _ = self.run_main(["--owner", "o", "--repos", ",".join(names)])
        self.assertEqual(code, 0)
        progress = [line for line in err.splitlines() if line.endswith(" failures")]
        self.assertEqual(len(progress), ft.PROGRESS_MAX_LINES)
        self.assertEqual(err.splitlines()[-1], "scanned 1000 repositories")

    def test_skipped_progress_lines_follow_the_same_limits(self):
        names = ["r%03d" % n for n in range(60)]
        _, out, err, _ = self.run_main(["--owner", "o", "--repos", ",".join(names)], handler=lambda p, q: http_error(404))
        lines = err.splitlines()
        self.assertEqual(len(lines), 41 + 1)  # 40, then position 50 only, then the summary
        self.assertEqual(lines[-2], "skipped r049: HTTP 404")
        self.assertEqual(lines[-1], "scanned 0 repositories")
        self.assertEqual(json.loads(out)["skipped_repo_count"], 60)

    def test_a_long_error_line_is_cut(self):
        _, _, err, _ = self.run_main(["--owner", "o", "--repos", "r" * 600], handler=lambda p, q: http_error(500))
        self.assertLessEqual(len(err), ft.MAX_ERROR_CHARS + len("error: \n"))
        self.assertTrue(err.startswith("error: HTTP 500 on "))

    def test_days_limits_are_accepted(self):
        for days in ("1", "90"):
            code, out, _, _ = self.run_main(["--owner", "o", "--repos", "r", "--days", days])
            self.assertEqual(code, 0, days)
            self.assertEqual(json.loads(out)["window_days"], int(days))

    def test_progress_goes_to_stderr_without_test_names_or_token(self):
        failures = {"failure": [api_row("secret_test_id", "failure", "aaa", days_ago=1, name="Secret Widget Name")]}
        handler = analytics_handler(failures, {}, repos=["busy"])

        def with_discovery(path, query):
            if path.endswith("/repos/"):
                return page([{"name": "busy"}])
            return handler(path, query)

        code, out, err, _ = self.run_main(["--owner", "o"], handler=with_discovery)
        self.assertEqual(code, 0)
        self.assertEqual(err.splitlines(), [
            "discovering repositories...", "found 1 repository", "scanned busy: 1 failures", "scanned 1 repository"])
        self.assertNotIn("Secret Widget Name", err)
        self.assertNotIn("secret_test_id", err)
        self.assertNotIn(FAKE_TOKEN, out + err)

    def test_repo_404_progress_line(self):
        _, _, err, _ = self.run_main(["--owner", "o", "--repos", "r"], handler=lambda p, q: http_error(404))
        self.assertIn("skipped r: HTTP 404\n", err)

    def test_network_error_exits_3_without_a_token(self):
        code, out, err, _ = self.run_main(
            ["--owner", "o", "--repos", "r"], handler=lambda p, q: socket.timeout("timed out"))
        self.assertEqual(code, 3)
        self.assertIn("network error", err)
        self.assertNotIn(FAKE_TOKEN, out + err)

    def test_check_auth_network_error(self):
        code, out, _, _ = self.run_main(["--owner", "o", "--check-auth"], handler=lambda p, q: socket.timeout("x"))
        self.assertEqual((code, out), (3, "auth failed: network error\n"))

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
        self.assertEqual(sorted(report), sorted([
            "generated_at", "owner", "window_days", "since", "repo_count", "repos", "skipped_repo_count",
            "skipped_repos", "flaky_count", "flaky", "always_failing_count", "always_failing_truncated",
            "always_failing", "output_truncated"]))
        self.assertEqual(report["window_days"], 7)
        self.assertEqual(report["repos"][0]["repo"], "r")
        self.assertEqual(sorted(report["repos"][0]), sorted(
            ["repo", "failures_in_window", "commits_with_failures", "commits_checked", "truncated",
             "insufficient_evidence", "always_failing_count"]))
        self.assertEqual((report["repo_count"], report["flaky_count"], report["always_failing_count"]), (1, 0, 0))
        self.assertIs(report["output_truncated"], False)
        self.assertIs(report["always_failing_truncated"], False)

    def test_end_to_end_json_and_markdown(self):
        failures = {"failure": [api_row("t1", "failure", "aaa", upload=1, days_ago=1, message="expected 1 got 2")]}
        passes = {"aaa": [api_row("t1", "pass", "aaa", upload=2)]}
        handler = analytics_handler(failures, passes)
        code, out, _, _ = self.run_main(["--owner", "o", "--repos", "r"], handler=handler)
        self.assertEqual(code, 0)
        flaky = json.loads(out)["flaky"][0]
        self.assertEqual(sorted(flaky), sorted([
            "repo", "test_id", "name", "classname", "filename", "testsuites", "score", "distinct_commits",
            "distinct_branches", "last_failure", "same_commit_flip_count", "same_commit_flips",
            "intermittent_count", "intermittent", "signature_count", "signatures"]))
        self.assertEqual((flaky["same_commit_flip_count"], flaky["intermittent_count"], flaky["signature_count"]),
                         (1, 0, 1))
        self.assertEqual(sorted(flaky["same_commit_flips"][0]),
                         ["branch", "commit_sha", "fail_uploads", "pass_uploads"])
        self.assertEqual(flaky["filename"], SUITE)
        self.assertEqual(sorted(flaky["signatures"][0]), ["count", "signature"])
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
        self.assertIn("Skipped (1 of 1): gone (HTTP 404)", out)
        self.assertIn("| busy |", out)
        self.assertIn("Widget t1", out)
        self.assertIn("## Always failing (1 of 1)", out)

    def test_repo_404_is_skipped(self):
        code, out, _, _ = self.run_main(["--owner", "o", "--repos", "r"], handler=lambda p, q: http_error(404))
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["skipped_repos"], [{"repo": "r", "reason": "HTTP 404"}])

    def test_markdown_escapes_pipes_and_renders_empty_sections(self):
        report = ft.build_report("o", 1, NOW, NOW, [], [], 10)
        text = ft.render_markdown(report)
        self.assertEqual(text.count("None."), 2)
        self.assertEqual(ft._cell("a|b\nc"), "a\\|b c")


def long_row(test_id, outcome, sha, branch, upload, hours_ago, message="boom", name_chars=500):
    """A parsed row with very long names, to push the output toward its limit."""
    row = api_row(test_id, outcome, sha, branch, upload, message=message)
    row["computed_name"] = "N" * name_chars
    row["classname"] = "C" * 300
    row["testsuite"] = "spec/" + "s/" * 300 + "x_spec.rb"
    row["filename"] = "spec/" + "f/" * 300 + "x_spec.rb"
    out = ft._normalize(row, "pass" if outcome == "pass" else "fail")
    out["ts"] = NOW - datetime.timedelta(hours=hours_ago)
    return out


def worst_case_report(repo_total=120, flaky_total=12, commits=100, always_per_repo=5, skipped_total=50):
    """A report from a synthetic worst case: many repos, flaky tests that flipped on 100 commits each
    on many branches with long names and many distinct failure texts, and hundreds of always-failing
    tests. Test t<i> has i+1 branches, so a higher i scores higher."""
    results = []
    for index in range(repo_total):
        repo = "repo-%03d-%s" % (index, "r" * 80)
        rows = []
        if index == 0:
            for i in range(flaky_total):
                for k in range(commits):
                    sha = "%038d%02d" % (k, i)
                    branch = "b%d-%s" % (k % (i + 1), "x" * 200)
                    kind = "failure kind %s %s" % (chr(97 + k % 10), "w" * 300)
                    rows.append(long_row("t%02d" % i, "failure", sha, branch, 1, k + i, kind))
                    rows.append(long_row("t%02d" % i, "pass", sha, branch, 2, k + i))
                for j in range(6):  # branches where the outcome changes (intermittent evidence)
                    for step, outcome in enumerate(("failure", "pass", "failure")):
                        rows.append(long_row("t%02d" % i, outcome, "i%02d%d%d" % (i, j, step), "ib%d-%s" % (j, "y" * 200),
                                             1, 5000 + j * 10 + step))
        for j in range(always_per_repo):
            for k in range(3 + (index + j) % 20):
                rows.append(long_row("a-%03d-%d" % (index, j), "failure", "ac%03d%d%02d" % (index, j, k), "main", 1, k + 1,
                                     "always broken " + "q" * 300))
        flaky, always, insufficient = ft.analyze(repo, rows, 3)
        stats = {"failures_in_window": len(rows), "commits_with_failures": 100, "commits_checked": 100,
                 "truncated": index % 2 == 0}
        results.append((repo, stats, flaky, always, insufficient))
    skipped = [{"repo": "skipped-%03d-%s" % (n, "s" * 80), "reason": "HTTP 404"} for n in range(skipped_total)]
    return ft.build_report("o", 14, NOW - datetime.timedelta(days=14), NOW, results, skipped, 10)


class OutputBoundTests(unittest.TestCase):
    # The sections the guard can trim, in the order of its steps. "repos" is trimmed twice (first the
    # repos without a listed entry, later the rest), so it can be named first or after flaky_details.
    LADDER = ["repos", "skipped_repos", "always_failing", "flaky_details", "flaky"]

    def assert_trim_order(self, trimmed, label=""):
        self.assertTrue(set(trimmed) <= set(self.LADDER), label)
        self.assertEqual(len(trimmed), len(set(trimmed)), label)
        without_repos = [s for s in trimmed if s != "repos"]
        self.assertEqual(without_repos, [s for s in self.LADDER if s in without_repos], label)
        if "repos" in trimmed and "flaky" in trimmed:
            self.assertLess(trimmed.index("repos"), trimmed.index("flaky"), label)

    @classmethod
    def setUpClass(cls):
        cls.report = worst_case_report()
        cls.expected_flaky = ["t%02d" % i for i in range(11, 1, -1)]  # the ten highest scores first
        cls.big_always = max(a["failed_commits"] for a in cls.report["always_failing"])

    def fitted(self, fmt, limit=None):
        report = copy.deepcopy(self.report)
        if limit is None:
            return report, ft.render_report(report, fmt)
        render = ft.render_markdown if fmt == "markdown" else ft.json_text
        return report, render(ft.fit_report(report, render, limit))

    def test_the_worst_case_is_far_over_the_limit_before_the_guard(self):
        self.assertGreater(len(ft.json_text(self.report)), 2 * ft.OUTPUT_LIMIT)

    def test_worst_case_json_stays_under_the_limit_and_keeps_the_top_entries(self):
        _, text = self.fitted("json")
        self.assertLessEqual(len(text), ft.OUTPUT_LIMIT)
        self.assertLess(ft.OUTPUT_LIMIT, 30000)
        data = json.loads(text)
        self.assertIs(data["output_truncated"], True)
        self.assert_trim_order(data["trimmed"])
        ids = [item["test_id"] for item in data["flaky"]]
        self.assertGreaterEqual(len(ids), 1)
        self.assertEqual(ids, self.expected_flaky[:len(ids)])
        self.assertEqual([item["score"] for item in data["flaky"]], sorted((i["score"] for i in data["flaky"]), reverse=True))
        # The totals survive the trimming.
        self.assertEqual(data["flaky_count"], 12)
        self.assertEqual(data["repo_count"], 120)
        self.assertEqual(data["always_failing_count"], 600)
        self.assertEqual(data["skipped_repo_count"], 50)
        self.assertIs(data["always_failing_truncated"], True)
        for item in data["always_failing"]:
            self.assertGreaterEqual(item["failed_commits"], 3)
        if data["always_failing"]:
            self.assertEqual(data["always_failing"][0]["failed_commits"], self.big_always)
        # The compact form has no indent and one trailing newline.
        self.assertEqual(text.count("\n"), 1)

    def test_worst_case_markdown_stays_under_the_limit(self):
        _, text = self.fitted("markdown")
        self.assertLessEqual(len(text), ft.OUTPUT_LIMIT)
        self.assertRegex(text, r"## Flaky candidates \(\d+ of 12\)")
        self.assertIn("N" * ft.MAX_NAME_CHARS, text)  # a long name, clipped
        self.assertNotIn("N" * (ft.MAX_NAME_CHARS + 1), text)

    def test_per_test_lists_are_capped_and_counts_are_totals(self):
        rows = []
        for k in range(100):
            sha = "%040d" % k
            rows.append(parsed("t1", "failure", sha, branch="main", upload=1, hours_ago=k + 1,
                               message="boom kind %s" % chr(97 + k % 10)))
            rows.append(parsed("t1", "pass", sha, branch="main", upload=2, hours_ago=k + 1))
        for j in range(8):
            for step, outcome in enumerate(("failure", "pass", "failure")):
                rows.append(parsed("t1", outcome, "i%d%d" % (j, step), branch="side-%d" % j,
                                   hours_ago=1000 + j * 10 + (2 - step)))
        flaky, _, _ = ft.analyze("<repo>", rows, 3)
        item = flaky[0]
        self.assertEqual(item["same_commit_flip_count"], 100)
        self.assertEqual(len(item["same_commit_flips"]), ft.MAX_FLIPS)
        self.assertEqual(item["intermittent_count"], 8)
        self.assertEqual(len(item["intermittent"]), ft.MAX_INTERMITTENT)
        self.assertEqual(item["signature_count"], 11)  # ten failure kinds, and "boom" on the side branches
        self.assertEqual(len(item["signatures"]), ft.MAX_SIGNATURES)
        # Newest first: the flips with the fewest hours ago, and the intermittent branches with the newest commit.
        self.assertEqual([f["commit_sha"] for f in item["same_commit_flips"]], ["%040d" % k for k in range(3)])
        self.assertEqual([i["branch"] for i in item["intermittent"]], ["side-0", "side-1", "side-2"])
        # The score counts every flip and branch change, not just the reported ones.
        self.assertEqual(item["score"], 2 * 100 + 8 * 2 + item["distinct_branches"])
        report = ft.build_report("<owner>", 14, NOW, NOW, [("<repo>", dict(STATS), flaky, [], 0)], [], 10)
        text = ft.render_report(report, "json")
        self.assertLess(len(text), ft.OUTPUT_LIMIT)
        self.assertIs(json.loads(text)["output_truncated"], False)
        self.assertNotIn("trimmed", json.loads(text))

    def test_long_text_fields_are_clipped(self):
        rows = [long_row("t" * 300, "failure", "aaa", "b" * 300, 1, 1), long_row("t" * 300, "pass", "aaa", "b" * 300, 2, 1)]
        flaky, _, _ = ft.analyze("r" * 300, rows, 3)
        item = flaky[0]
        self.assertEqual(len(item["repo"]), ft.MAX_REPO_CHARS)
        self.assertEqual(len(item["test_id"]), ft.MAX_ID_CHARS)
        self.assertEqual(len(item["name"]), ft.MAX_NAME_CHARS)
        self.assertEqual(len(item["classname"]), ft.MAX_CLASS_CHARS)
        self.assertEqual(len(item["filename"]), ft.MAX_NAME_CHARS)
        self.assertEqual([len(s) for s in item["testsuites"]], [ft.MAX_NAME_CHARS])
        self.assertEqual(len(item["same_commit_flips"][0]["branch"]), ft.MAX_BRANCH_CHARS)
        report = ft.build_report("o" * 300, 14, NOW, NOW, [("r" * 300, dict(STATS), flaky, [], 0)],
                                 [{"repo": "s" * 300, "reason": "x" * 300}], 10)
        self.assertEqual(len(report["owner"]), ft.MAX_OWNER_CHARS)
        self.assertEqual(len(report["repos"][0]["repo"]), ft.MAX_REPO_CHARS)
        self.assertEqual(len(report["skipped_repos"][0]["repo"]), ft.MAX_REPO_CHARS)
        self.assertEqual(len(report["skipped_repos"][0]["reason"]), ft.MAX_BRANCH_CHARS)

    def test_testsuites_are_capped(self):
        rows = []
        for suite in ("a_spec.rb", "b_spec.rb", "c_spec.rb"):
            row = parsed("t1", "failure", "aaa", upload=1)
            row["testsuite"] = suite
            rows.append(row)
        rows.append(parsed("t1", "pass", "aaa", upload=2))
        flaky, _, _ = ft.analyze("<repo>", rows, 3)
        self.assertEqual(flaky[0]["testsuites"], ["a_spec.rb", "b_spec.rb"])

    def test_always_failing_is_capped_with_per_repo_totals(self):
        results = []
        for index in range(3):
            rows = [parsed("a%03d-%d" % (n, index), "failure", "c%d" % k, hours_ago=k + 1)
                    for n in range(40) for k in range(3 + n % 5)]
            flaky, always, insufficient = ft.analyze("r%d" % index, rows, 3)
            results.append(("r%d" % index, dict(STATS), flaky, always, insufficient))
        report = ft.build_report("o", 14, NOW, NOW, results, [], 10)
        self.assertEqual(report["always_failing_count"], 120)
        self.assertEqual(len(report["always_failing"]), ft.MAX_ALWAYS_FAILING)
        self.assertIs(report["always_failing_truncated"], True)
        self.assertEqual([r["always_failing_count"] for r in report["repos"]], [40, 40, 40])
        commits = [a["failed_commits"] for a in report["always_failing"]]
        self.assertEqual(commits, sorted(commits, reverse=True))
        # 3 repos x 8 tests failed on 7 commits (24 places), and the 25th place goes to one with 6.
        self.assertEqual(commits, [7] * 24 + [6])

    def test_the_guard_trims_in_order_and_always_fits(self):
        flaky_before = 10
        for limit in (22000, 18000, 14000, 10000, 6000, 3000, 1500):
            _, text = self.fitted("json", limit)
            self.assertLessEqual(len(text), limit, limit)
            data = json.loads(text)
            self.assertTrue(data["output_truncated"], limit)
            trimmed = data["trimmed"]
            self.assert_trim_order(trimmed, limit)
            ids = [item["test_id"] for item in data["flaky"]]
            self.assertEqual(ids, self.expected_flaky[:len(ids)], limit)
            self.assertLessEqual(len(ids), flaky_before, limit)  # a lower limit never keeps more
            flaky_before = len(ids)

    def test_each_stage_of_the_ladder_is_reachable(self):
        seen = set()
        for limit in range(1200, 24000, 400):
            _, text = self.fitted("json", limit)
            if len(text) <= limit:
                seen.update(json.loads(text).get("trimmed", []))
        self.assertEqual(seen, set(self.LADDER))

    def test_a_limit_below_the_fixed_part_empties_every_list(self):
        report, text = self.fitted("json", 300)
        data = json.loads(text)
        for key in ("repos", "skipped_repos", "flaky", "always_failing"):
            self.assertEqual(data[key], [], key)
        self.assertEqual(data["trimmed"], self.LADDER)
        self.assertGreater(len(text), 300)  # the guard can't trim the fixed part

    def test_a_report_within_the_limit_is_left_alone(self):
        report = copy.deepcopy(self.report)
        small = ft.fit_report(report, ft.json_text, 10 ** 7)
        self.assertEqual(small, self.report)
        self.assertNotIn("trimmed", small)

    def test_markdown_counts_and_trim_note(self):
        _, text = self.fitted("markdown", 6000)
        self.assertLessEqual(len(text), 6000)
        self.assertRegex(text, r"Output trimmed to fit %d characters \(.*\)\. The counts are totals\." % ft.OUTPUT_LIMIT)
        self.assertRegex(text, r"## Repos \(\d+ of 120\)")
        self.assertRegex(text, r"## Flaky candidates \(\d+ of 12\)")
        self.assertRegex(text, r"## Always failing \(\d+ of 600\)")

    def test_main_prints_a_bounded_report_for_many_always_failing_tests(self):
        rows = [api_row("t%03d" % n, "failure", "c%d" % k, days_ago=k + 1, name="N" * 400)
                for n in range(150) for k in range(3 + n % 10)]
        handler = analytics_handler({"failure": rows}, {})
        outputs = {}
        for fmt in ("json", "markdown"):
            out, err = io.StringIO(), io.StringIO()
            code = ft.main(["--owner", "o", "--repos", "r", "--format", fmt], env={"CODECOV_API_TOKEN": FAKE_TOKEN},
                           opener=FakeApi(handler), out=out, err=err, now=NOW, sleep=lambda s: None)
            self.assertEqual(code, 0)
            self.assertLessEqual(len(out.getvalue()), ft.OUTPUT_LIMIT, fmt)
            outputs[fmt] = out.getvalue()
        data = json.loads(outputs["json"])
        self.assertEqual(data["always_failing_count"], 150)
        self.assertEqual(data["repos"][0]["always_failing_count"], 150)
        self.assertEqual(len(data["always_failing"]), ft.MAX_ALWAYS_FAILING)
        self.assertIs(data["always_failing_truncated"], True)
        self.assertEqual(data["always_failing"][0]["failed_commits"], 12)
        self.assertIn("## Always failing (25 of 150)", outputs["markdown"])


if __name__ == "__main__":
    unittest.main()
