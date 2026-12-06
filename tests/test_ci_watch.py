"""Unit tests for crons/ci_watch.py. Synthetic data only, no network, no gh.

Run: /usr/bin/python3 -m unittest discover -s tests -p 'test_*.py'
"""
import importlib.util
import json
import os
import sys
import types
import unittest


class Skip(Exception):
    pass


class Done(Exception):
    def __init__(self, message=""):
        super().__init__(message)
        self.message = message


class Report(Exception):
    pass


_kiro_crew = types.ModuleType("kiro_crew")
_cron_script = types.ModuleType("kiro_crew.cron_script")
_cron_script.Skip, _cron_script.Done, _cron_script.Report = Skip, Done, Report
_kiro_crew.cron_script = _cron_script
sys.modules["kiro_crew"] = _kiro_crew
sys.modules["kiro_crew.cron_script"] = _cron_script

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "crons", "ci_watch.py")
_spec = importlib.util.spec_from_file_location("ci_watch", SCRIPT)
cw = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cw)

SHA = "a" * 40
OTHER_SHA = "b" * 40
ARMED = 1_000_000
VIEW = ("pr", "view", "1", "-R", "o/r", "--json", "state,headRefOid")
CHECKS = ("pr", "checks", "1", "-R", "o/r", "--json", "name,bucket")


def message(**overrides):
    args = {"repo": "o/r", "pr": 1, "sha": SHA, "armed_at": ARMED}
    args.update(overrides)
    return json.dumps(args)


def view(state="OPEN", head=SHA):
    return (0, json.dumps({"state": state, "headRefOid": head}), "")


def checks(*pairs):
    return (0, json.dumps([{"name": n, "bucket": b} for n, b in pairs]), "")


class FakeGh:
    """Maps an argv tuple to (rc, out, err). Any other call fails the test."""

    def __init__(self, responses):
        self.responses = responses
        self.calls = []

    def __call__(self, args):
        self.calls.append(tuple(args))
        if tuple(args) not in self.responses:
            raise AssertionError("unexpected gh call: %r" % (args,))
        return self.responses[tuple(args)]


def run_check(msg, responses=None, elapsed=600):
    gh = FakeGh(responses or {})
    try:
        cw.check(msg, gh=gh, now=lambda: ARMED + elapsed)
    except (Skip, Done) as exc:
        return exc, gh
    raise AssertionError("check returned without Skip or Done")


class BadArgumentsTest(unittest.TestCase):
    def assert_bad(self, msg):
        exc, gh = run_check(msg)
        self.assertIsInstance(exc, Done)
        self.assertIn("bad arguments", exc.message)
        self.assertEqual(gh.calls, [])

    def test_bad_json(self):
        self.assert_bad("not json")

    def test_none_message(self):
        self.assert_bad(None)

    def test_json_not_an_object(self):
        self.assert_bad("[1]")

    def test_bad_repo(self):
        self.assert_bad(message(repo="o/r; rm -rf x"))

    def test_repo_not_a_string(self):
        self.assert_bad(message(repo=5))

    def test_pr_zero(self):
        self.assert_bad(message(pr=0))

    def test_pr_string(self):
        self.assert_bad(message(pr="1"))

    def test_pr_bool(self):
        self.assert_bad(message(pr=True))

    def test_bad_sha(self):
        self.assert_bad(message(sha="abc"))

    def test_sha_not_a_string(self):
        self.assert_bad(message(sha=1))

    def test_sha_uppercase(self):
        self.assert_bad(message(sha="A" * 40))

    def test_missing_armed_at(self):
        args = json.loads(message())
        del args["armed_at"]
        self.assert_bad(json.dumps(args))

    def test_armed_at_bool(self):
        self.assert_bad(message(armed_at=True))


class ExitPathTest(unittest.TestCase):
    def test_timeout_makes_no_gh_call(self):
        exc, gh = run_check(message(), elapsed=cw.TIMEOUT_SECS)
        self.assertIsInstance(exc, Done)
        self.assertIn("still pending on aaaaaaa", exc.message)
        self.assertEqual(gh.calls, [])

    def test_just_before_timeout_still_calls_gh(self):
        exc, gh = run_check(message(), {VIEW: view(), CHECKS: checks(("t", "pending"))}, elapsed=cw.TIMEOUT_SECS - 1)
        self.assertIsInstance(exc, Skip)
        self.assertEqual(len(gh.calls), 2)

    def test_merged(self):
        exc, _ = run_check(message(), {VIEW: view(state="MERGED")})
        self.assertIsInstance(exc, Done)
        self.assertIn("merged", exc.message)

    def test_closed(self):
        exc, _ = run_check(message(), {VIEW: view(state="CLOSED")})
        self.assertIsInstance(exc, Done)
        self.assertIn("closed", exc.message)

    def test_head_moved_names_both_shas(self):
        exc, _ = run_check(message(), {VIEW: view(head=OTHER_SHA)})
        self.assertIsInstance(exc, Done)
        self.assertIn("from aaaaaaa to bbbbbbb", exc.message)

    def test_view_failure_raises(self):
        with self.assertRaises(RuntimeError):
            run_check(message(), {VIEW: (1, "", "boom")})


class ChecksTest(unittest.TestCase):
    def go(self, checks_result, elapsed=600):
        return run_check(message(), {VIEW: view(), CHECKS: checks_result}, elapsed=elapsed)

    def test_no_checks_before_cap_skips(self):
        exc, _ = self.go((1, "", "no checks reported on the 'x' branch"), elapsed=cw.NO_CHECKS_SECS - 1)
        self.assertIsInstance(exc, Skip)

    def test_no_checks_at_cap_is_done(self):
        exc, _ = self.go((1, "", "no checks reported on the 'x' branch"), elapsed=cw.NO_CHECKS_SECS)
        self.assertIsInstance(exc, Done)
        self.assertIn("no checks reported on aaaaaaa in 30 minutes", exc.message)

    def test_empty_list_counts_as_no_checks(self):
        exc, _ = self.go(checks())
        self.assertIsInstance(exc, Skip)

    def test_only_gate_counts_as_no_checks(self):
        exc, _ = self.go(checks(("policy-bot", "pending")))
        self.assertIsInstance(exc, Skip)

    def test_pending_check_skips(self):
        exc, _ = self.go(checks(("build", "pass"), ("lint", "pending")))
        self.assertIsInstance(exc, Skip)

    def test_gate_pending_does_not_hold(self):
        exc, _ = self.go(checks(("build", "pass"), ("policy-bot", "pending")))
        self.assertIsInstance(exc, Done)
        self.assertIn("1 passed, 0 failed", exc.message)
        self.assertIn("Awaiting approval: policy-bot.", exc.message)

    def test_gate_passed_is_not_listed(self):
        exc, _ = self.go(checks(("build", "pass"), ("policy-bot", "pass")))
        self.assertIsInstance(exc, Done)
        self.assertNotIn("Awaiting approval", exc.message)
        self.assertIn("1 passed", exc.message)

    def test_settled_before_min_wait_skips(self):
        exc, _ = self.go(checks(("build", "pass")), elapsed=cw.MIN_WAIT_SECS - 1)
        self.assertIsInstance(exc, Skip)

    def test_settled_at_min_wait_is_done(self):
        exc, _ = self.go(checks(("build", "pass")), elapsed=cw.MIN_WAIT_SECS)
        self.assertIsInstance(exc, Done)

    def test_failure_names_listed_and_others_counted(self):
        exc, _ = self.go(checks(("a", "pass"), ("b", "fail"), ("c", "skipping"), ("d", "cancel")))
        self.assertIsInstance(exc, Done)
        self.assertIn("1 passed, 1 failed (b), 2 skipped or cancelled.", exc.message)
        self.assertTrue(exc.message.startswith("CI watch o/r#1: checks finished on aaaaaaa"))

    def test_exit_8_with_json_parses(self):
        exc, _ = self.go((8, json.dumps([{"name": "a", "bucket": "pending"}]), ""))
        self.assertIsInstance(exc, Skip)

    def test_exit_0_with_bad_json_raises(self):
        with self.assertRaises(RuntimeError):
            self.go((0, "not json", ""))

    def test_exit_0_with_non_list_raises(self):
        with self.assertRaises(RuntimeError):
            self.go((0, "{}", ""))

    def test_exit_1_without_marker_raises(self):
        with self.assertRaises(RuntimeError):
            self.go((1, "", "HTTP 502"))

    def test_other_exit_code_raises(self):
        with self.assertRaises(RuntimeError):
            self.go((2, "[]", ""))

    def test_name_is_cleaned_and_cut(self):
        bad = "x\n" + "y" * 100
        exc, _ = self.go(checks((bad, "fail")))
        self.assertIn("(x_" + "y" * 58 + ")", exc.message)
        self.assertNotIn("\n", exc.message)

    def test_more_than_ten_names_are_capped(self):
        exc, _ = self.go(checks(*[("c%d" % i, "fail") for i in range(12)]))
        self.assertIn("c9, and 2 more", exc.message)
        self.assertNotIn("c10", exc.message)


class MessageTest(unittest.TestCase):
    def test_every_done_message_ends_with_act_line(self):
        cases = [
            run_check("bad")[0],
            run_check(message(), elapsed=cw.TIMEOUT_SECS)[0],
            run_check(message(), {VIEW: view(state="MERGED")})[0],
            run_check(message(), {VIEW: view(head=OTHER_SHA)})[0],
            run_check(message(), {VIEW: view(), CHECKS: checks(("a", "pass"))})[0],
            run_check(message(), {VIEW: view(), CHECKS: checks()}, elapsed=cw.NO_CHECKS_SECS)[0],
        ]
        for exc in cases:
            self.assertIsInstance(exc, Done)
            self.assertTrue(exc.message.endswith(cw.ACT_LINE), exc.message)

    def test_argv_uses_repo_flag_and_no_shell_string(self):
        _, gh = run_check(message(), {VIEW: view(), CHECKS: checks(("a", "pass"))})
        self.assertEqual(gh.calls, [VIEW, CHECKS])
        for call in gh.calls:
            self.assertIn("-R", call)
            self.assertEqual(call[call.index("-R") + 1], "o/r")


class RunTest(unittest.TestCase):
    def test_run_passes_message_through(self):
        seen = {}

        def fake_gh(args):
            seen["args"] = tuple(args)
            return view(state="MERGED")

        original_gh, original_time = cw._gh, cw.time.time
        cw._gh = fake_gh
        cw.time.time = lambda: ARMED + 600
        try:
            with self.assertRaises(Done):
                cw.run(types.SimpleNamespace(message=message()))
        finally:
            cw._gh, cw.time.time = original_gh, original_time
        self.assertEqual(seen["args"], VIEW)

    def test_gh_runs_without_a_shell(self):
        calls = {}

        def fake_run(argv, **kwargs):
            calls["argv"], calls["kwargs"] = argv, kwargs
            return types.SimpleNamespace(returncode=3, stdout="out", stderr="err")

        original = cw.subprocess.run
        cw.subprocess.run = fake_run
        try:
            self.assertEqual(cw._gh(["pr", "view"]), (3, "out", "err"))
        finally:
            cw.subprocess.run = original
        self.assertEqual(calls["argv"], ["gh", "pr", "view"])
        self.assertNotIn("shell", calls["kwargs"])
        self.assertEqual(calls["kwargs"]["timeout"], 30)


if __name__ == "__main__":
    unittest.main()
