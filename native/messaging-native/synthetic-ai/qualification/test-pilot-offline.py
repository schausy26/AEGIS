#!/usr/bin/env python3
"""Offline tests for orchestrator decisions. Runs no heavy suites."""
import contextlib
import importlib.util
import io
import pathlib
import tempfile
import unittest

PATH = pathlib.Path(__file__).with_name("pilot-offline.py")
spec = importlib.util.spec_from_file_location("pilot_offline", PATH)
orchestrator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(orchestrator)

READINESS_PATH = pathlib.Path(__file__).with_name("pilot-readiness.py")
rspec = importlib.util.spec_from_file_location("pilot_readiness", READINESS_PATH)
readiness = importlib.util.module_from_spec(rspec)
rspec.loader.exec_module(readiness)

class OrchestratorTests(unittest.TestCase):
    def test_selection_per_mode(self):
        self.assertEqual(orchestrator.selection("diagnostics-only"),
                         ["diagnostics-parser", "readiness-parser", "dashboard-parser",
                          "orchestrator-parser"])
        self.assertNotIn("signed-mock", orchestrator.selection("quick"))
        self.assertIn("signed-mock", orchestrator.selection("full"))
        self.assertEqual(orchestrator.selection("console-tests"), ["console", "route-suites"])

    def test_required_suites_match_readiness(self):
        self.assertEqual(set(orchestrator.REQUIRED), set(readiness.REQUIRED_SUITES))

    def test_final_status_is_honest(self):
        ready = {"simulation": "READY", "regression": "READY"}
        self.assertEqual(orchestrator.final_status(
            [{"id": "console", "status": "PASS"}], ready), "PASS")
        self.assertEqual(orchestrator.final_status(
            [{"id": "console", "status": "PASS"}],
            {"simulation": "READY", "regression": "NOT READY"}), "PARTIAL")
        self.assertEqual(orchestrator.final_status(
            [{"id": "console", "status": "FAIL"}], ready), "FAIL")
        self.assertEqual(orchestrator.final_status(
            [{"id": "signed-mock", "status": "SKIP"}], ready), "PARTIAL")

    def test_levels_are_parsed_from_the_report(self):
        text = "\n".join([
            "STATIC: READY",
            "SIMULATION: READY (6 paired records: 1 success, 5 refusal)",
            "REGRESSION SUITE: NOT ASSESSED",
            "LIVE DEPLOYMENT: BLOCKED (9 gates)",
        ])
        levels = orchestrator.parse_levels(text)
        self.assertEqual(levels["static"], "READY")
        self.assertEqual(levels["simulation"], "READY")
        self.assertEqual(levels["regression"], "NOT ASSESSED")
        self.assertEqual(levels["live"], "BLOCKED")

    def test_not_ready_levels_are_not_mistaken_for_ready(self):
        levels = orchestrator.parse_levels(
            "STATIC: READY\nSIMULATION: NOT READY\nREGRESSION SUITE: NOT READY\n")
        self.assertEqual(levels["simulation"], "NOT READY")
        self.assertEqual(levels["regression"], "NOT READY")

    def test_report_only_without_a_run_is_usage_error(self):
        original = orchestrator.LATEST
        with tempfile.TemporaryDirectory() as folder:
            orchestrator.LATEST = pathlib.Path(folder, "latest.txt")
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
                code = orchestrator.report_only()
        orchestrator.LATEST = original
        self.assertEqual(code, 2)
        self.assertIn("No previous run", output.getvalue())


if __name__ == "__main__":
    unittest.main(verbosity=2)
