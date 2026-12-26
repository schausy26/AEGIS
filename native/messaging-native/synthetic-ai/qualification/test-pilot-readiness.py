#!/usr/bin/env python3
"""Offline tests for the Phase 2.5 readiness report. No socket or model."""
import contextlib
import importlib.util
import io
import json
import pathlib
import tempfile
import unittest

PATH = pathlib.Path(__file__).with_name("pilot-readiness.py")
spec = importlib.util.spec_from_file_location("pilot_readiness", PATH)
readiness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(readiness)

SUCCESS = "phase25 stage=request result=CLEANUP_AND_RESPONSE_PASS"
TIMING = ("phase25 stage=request timings_ms auth=2 request=1 admission=3 guardian=4 "
          "handshake=5 ready=100 tokenize=7 generation=50 cleanup=9 encode=1 write=1 total=183")
REFUSAL = "phase25 stage=request result=REFUSED step=tokenize reason=frame"
DUAL = REFUSAL + " cleanup_reason=recovery_required"


class ReadinessTests(unittest.TestCase):
    def run_report(self, text=None, raw=None, summary=None, path=None):
        with tempfile.TemporaryDirectory() as folder:
            args = []
            target = path
            if text is not None or raw is not None:
                target = str(pathlib.Path(folder, "pilot.log"))
                if raw is not None:
                    pathlib.Path(target).write_bytes(raw)
                else:
                    pathlib.Path(target).write_text(text)
            if target is not None:
                args = ["--log", target]
            if summary is not None:
                summary_path = pathlib.Path(folder, "summary.json")
                summary_path.write_text(json.dumps(summary))
                args += ["--summary", str(summary_path)]
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = readiness.main(args)
            return code, output.getvalue()

    def test_no_log_is_static_only(self):
        code, output = self.run_report()
        self.assertEqual(code, 1)
        self.assertIn("STATIC: READY", output)
        self.assertIn("SIMULATION: NOT ASSESSED", output)
        self.assertIn("STATIC READY ONLY", output)
        self.assertNotIn("SIMULATION: READY", output)

    def test_empty_log_is_not_ready(self):
        code, output = self.run_report("\n  \n")
        self.assertEqual(code, 1)
        self.assertIn("log is empty", output)
        self.assertIn("SIMULATION: NOT READY", output)
        self.assertIn("Verdict: NOT READY", output)
        self.assertNotIn("SIMULATION: READY", output)

    def test_truncated_log_is_not_ready(self):
        code, output = self.run_report(SUCCESS + "\n" + TIMING[:-12])
        self.assertEqual(code, 1)
        self.assertIn("malformed or unpaired records", output)
        self.assertIn("Verdict: NOT READY", output)
        self.assertNotIn("SIMULATION: READY", output)

    def test_malformed_log_is_not_ready(self):
        code, output = self.run_report(REFUSAL.replace("frame", "private") + "\n" + TIMING)
        self.assertEqual(code, 1)
        self.assertIn("STATIC: READY", output)
        self.assertIn("SIMULATION: NOT READY", output)
        self.assertIn("Verdict: NOT READY", output)
        self.assertNotIn("SIMULATION: READY", output)

    def test_invalid_utf8_is_rejected(self):
        code, output = self.run_report(raw=b"\xff\xfe\x00phase25 stage=request\n")
        self.assertEqual(code, 1)
        self.assertIn("invalid UTF-8", output)
        self.assertIn("SIMULATION: NOT READY", output)
        self.assertIn("Verdict: NOT READY", output)

    def test_unreadable_path_is_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = readiness.main(["--log", str(pathlib.Path(folder, "missing.log"))])
        self.assertEqual(code, 1)
        self.assertIn("could not be read", output.getvalue())
        self.assertNotIn(folder, output.getvalue())
        self.assertIn("Verdict: NOT READY", output.getvalue())

    def test_valid_log_needs_the_regression_summary(self):
        code, output = self.run_report("\n".join([SUCCESS, TIMING, REFUSAL, TIMING]))
        self.assertEqual(code, 1)
        self.assertIn("SIMULATION: READY", output)
        self.assertIn("REGRESSION SUITE: NOT ASSESSED", output)
        self.assertIn("Full-suite evidence is not supplied", output)
        self.assertIn("LIVE DEPLOYMENT: BLOCKED", output)

    def test_passing_summary_completes_readiness(self):
        suites = [{"id": name, "status": "PASS"} for name in readiness.REQUIRED_SUITES]
        code, output = self.run_report("\n".join([SUCCESS, TIMING, REFUSAL, TIMING]),
                                       summary={"suites": suites})
        self.assertEqual(code, 0)
        self.assertIn("SIMULATION: READY", output)
        self.assertIn("REGRESSION SUITE: READY", output)
        self.assertIn("Verdict: SIMULATION AND REGRESSION READY", output)
        self.assertIn("LIVE DEPLOYMENT: BLOCKED", output)

    def test_failed_suite_blocks_readiness(self):
        suites = [{"id": name, "status": "PASS" if name != "signed-mock" else "FAIL"}
                  for name in readiness.REQUIRED_SUITES]
        code, output = self.run_report("\n".join([SUCCESS, TIMING, REFUSAL, TIMING]),
                                       summary={"suites": suites})
        self.assertEqual(code, 1)
        self.assertIn("REGRESSION SUITE: NOT READY", output)
        self.assertIn("signed-mock did not pass", output)
        self.assertIn("Verdict: NOT READY", output)

    def test_missing_suite_blocks_readiness(self):
        suites = [{"id": name, "status": "PASS"}
                  for name in readiness.REQUIRED_SUITES if name != "console"]
        code, output = self.run_report("\n".join([SUCCESS, TIMING, REFUSAL, TIMING]),
                                       summary={"suites": suites})
        self.assertEqual(code, 1)
        self.assertIn("console did not pass", output)

    def test_multi_log_mixture_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            good = pathlib.Path(folder, "good.log")
            empty = pathlib.Path(folder, "empty.log")
            good.write_text("\n".join([SUCCESS, TIMING, REFUSAL, TIMING]))
            empty.write_text("")
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = readiness.main(["--log", str(good), "--log", str(empty)])
        self.assertEqual(code, 1)
        self.assertIn("log is empty", output.getvalue())
        self.assertIn("SIMULATION: NOT READY", output.getvalue())

    def test_missing_success_is_insufficient(self):
        code, output = self.run_report("\n".join([REFUSAL, TIMING]))
        self.assertEqual(code, 1)
        self.assertIn("no successful request record", output)
        self.assertIn("SIMULATION: NOT READY", output)

    def test_missing_refusal_is_insufficient(self):
        code, output = self.run_report("\n".join([SUCCESS, TIMING]))
        self.assertEqual(code, 1)
        self.assertIn("no refusal record", output)
        self.assertIn("SIMULATION: NOT READY", output)

    def test_dual_failure_log_is_valid_evidence(self):
        code, output = self.run_report("\n".join([SUCCESS, TIMING, DUAL, TIMING]))
        self.assertEqual(code, 1)
        self.assertIn("1 retirement", output)
        self.assertIn("SIMULATION: READY", output)
        self.assertIn("REGRESSION SUITE: NOT ASSESSED", output)

    def test_malformed_summary_is_not_ready(self):
        code, output = self.run_report("\n".join([SUCCESS, TIMING, REFUSAL, TIMING]),
                                       summary={"suites": [{"id": "console", "status": "DONE"}]})
        self.assertEqual(code, 1)
        self.assertIn("summary has an invalid suite entry", output)
        self.assertIn("REGRESSION SUITE: NOT READY", output)

    def test_markdown_verdict_is_negative_for_bad_log(self):
        with tempfile.TemporaryDirectory() as folder:
            log = pathlib.Path(folder, "pilot.log")
            log.write_text("\n")
            target = pathlib.Path(folder, "report.md")
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = readiness.main(["--log", str(log), "--markdown", str(target)])
            text = target.read_text()
        self.assertEqual(code, 1)
        self.assertIn("Verdict: NOT READY", text)
        self.assertNotIn("SIMULATION READY", text)


if __name__ == "__main__":
    unittest.main(verbosity=2)
