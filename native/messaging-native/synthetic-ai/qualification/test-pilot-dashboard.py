#!/usr/bin/env python3
"""Offline tests for the static diagnostic dashboard. No network access."""
import contextlib
import importlib.util
import io
import json
import pathlib
import tempfile
import unittest

PATH = pathlib.Path(__file__).with_name("pilot-dashboard.py")
spec = importlib.util.spec_from_file_location("pilot_dashboard", PATH)
dashboard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dashboard)

SUCCESS = "phase25 stage=request result=CLEANUP_AND_RESPONSE_PASS"
TIMING = ("phase25 stage=request timings_ms auth=1 request=1 admission=1 guardian=2 "
          "handshake=3 ready=120 tokenize=2 generation=300 cleanup=4 encode=1 write=1 total=436")
REFUSAL = "phase25 stage=request result=REFUSED step=validateAnswer reason=timeout"
TIMING_FAILURE = ("phase25 stage=request timings_ms auth=1 request=1 admission=1 guardian=2 "
                  "handshake=3 ready=110 tokenize=2 generation=5000 cleanup=9 total=5129")

class DashboardTests(unittest.TestCase):
    def build(self, log_text, suites=None, readiness=None, checkpoint="abc1234"):
        folder = tempfile.mkdtemp()
        summary_path = pathlib.Path(folder, "summary.json")
        log_path = pathlib.Path(folder, "pilot.log")
        output = pathlib.Path(folder, "dashboard.html")
        summary = {
            "checkpoint": checkpoint,
            "mode": "full",
            "finished": "2026-12-15T12:00:00",
            "readiness": readiness or {
                "static": "READY", "simulation": "READY",
                "regression": "READY", "live": "BLOCKED",
            },
            "suites": suites or [
                {"id": "console", "status": "PASS", "detail": "19 scenarios"},
                {"id": "signed-mock", "status": "PASS", "detail": "all checks"},
            ],
            "conversation": {"commands": 10, "pings": 1, "asks": 7, "replies": 8,
                             "resets": 1, "replay_refusals": 1},
        }
        summary_path.write_text(json.dumps(summary))
        log_path.write_text(log_text)
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            code = dashboard.main(["--summary", str(summary_path), "--output", str(output),
                                   "--log", str(log_path)])
        self.assertEqual(code, 0)
        return output.read_text()

    def test_sections_and_counts(self):
        text = self.build("\n".join([SUCCESS, TIMING, REFUSAL, TIMING_FAILURE]))
        for heading in ["Overview", "Regression suites", "Conversation simulation",
                        "Phase timings", "Failure analysis", "Readiness checklist"]:
            self.assertIn(heading, text)
        self.assertIn("Checkpoint", text)
        self.assertIn("abc1234", text)
        self.assertIn("validateAnswer", text)
        self.assertIn("timeout", text)
        self.assertIn("generation", text)
        self.assertIn("UNKNOWN", text)  # live values stay unknown
        self.assertIn("BLOCKED", text)
        self.assertIn("Checks executed", text)
        self.assertIn("Success ms", text)
        self.assertIn("Refusal records", text)
        self.assertIn("Investigation:", text)
        self.assertIn("Cleanup failure handling", text)
        self.assertIn("No scripts", text)
        self.assertNotIn("http://", text)
        self.assertNotIn("https://", text)
        self.assertIn("1 diagnostic log(s) supplied", text)
        self.assertNotIn("pilot.log", text)
        self.assertNotIn("/Users/", text)

    def test_cleanup_failure_is_visible(self):
        text = self.build("\n".join([
            SUCCESS, TIMING,
            REFUSAL + " cleanup_reason=recovery_required", TIMING_FAILURE]))
        self.assertIn("Cleanup failure handling", text)
        self.assertIn("cleanup failure record(s)", text)
        self.assertIn("REQUIRED", text)

    def test_not_ready_readiness_is_counted(self):
        text = self.build(
            "\n".join([SUCCESS, TIMING]),
            suites=[{"id": "console", "status": "PASS", "checks": 17},
                    {"id": "readiness-report", "status": "NOT READY", "checks": None}],
            readiness={"static": "READY", "simulation": "READY",
                       "regression": "NOT READY", "live": "BLOCKED"},
        )
        self.assertIn("Suites not ready", text)
        self.assertIn("NOT READY", text)

    def test_empty_log_shows_empty_state(self):
        text = self.build("")
        self.assertIn("No refusal records were supplied.", text)
        self.assertIn("Request records", text)
        self.assertIn("0", text)

    def test_html_is_escaped(self):
        text = self.build(
            "\n".join([REFUSAL, TIMING_FAILURE]),
            suites=[{"id": "console", "status": "PASS",
                     "detail": "<script>alert(1)</script>"}],
            checkpoint="<img src=x onerror=alert(1)>",
        )
        self.assertNotIn("<script>alert(1)</script>", text)
        self.assertNotIn("<img src=x", text)
        self.assertIn("&lt;script&gt;alert(1)&lt;/script&gt;", text)
        self.assertIn("&lt;img src=x onerror=alert(1)&gt;", text)

    def test_failed_and_skipped_suites_are_visible(self):
        text = self.build(
            "\n".join([SUCCESS, TIMING]),
            suites=[{"id": "console", "status": "FAIL", "detail": "one scenario failed"},
                    {"id": "signed-mock", "status": "SKIP", "detail": "quick mode"}],
            readiness={"static": "READY", "simulation": "NOT ASSESSED",
                       "regression": "NOT READY", "live": "BLOCKED"},
        )
        self.assertIn("one scenario failed", text)
        self.assertIn("quick mode", text)
        self.assertIn("Suites failed", text)
        self.assertIn("NOT ASSESSED", text)

    def test_unreadable_log_is_reported(self):
        folder = tempfile.mkdtemp()
        summary = pathlib.Path(folder, "summary.json")
        summary.write_text(json.dumps({"checkpoint": "abc", "suites": []}))
        output = pathlib.Path(folder, "dashboard.html")
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            code = dashboard.main(["--summary", str(summary), "--output", str(output),
                                   "--log", str(pathlib.Path(folder, "missing.log"))])
        self.assertEqual(code, 0)
        text = output.read_text()
        self.assertIn("log could not be read", text)
        self.assertIn("Parse errors", text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
