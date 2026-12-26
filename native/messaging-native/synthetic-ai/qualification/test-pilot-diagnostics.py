#!/usr/bin/env python3
"""Offline tests for the Phase 2.5 diagnostic parser. No socket or model."""
import importlib.util
import pathlib
import unittest

PATH = pathlib.Path(__file__).with_name("pilot-diagnostics.py")
spec = importlib.util.spec_from_file_location("pilot_diagnostics", PATH)
diagnostics = importlib.util.module_from_spec(spec)
spec.loader.exec_module(diagnostics)

SUCCESS = "phase25 stage=request result=CLEANUP_AND_RESPONSE_PASS"
TIMING = ("phase25 stage=request timings_ms auth=2 request=1 admission=3 guardian=4 "
          "handshake=5 ready=1200 tokenize=7 generation=5000 cleanup=9 encode=1 write=1 total=6233")
REFUSAL = "phase25 stage=request result=REFUSED step=tokenize reason=frame"
DUAL = REFUSAL + " cleanup_reason=recovery_required"


class ParseTests(unittest.TestCase):
    def test_success_and_refusal_are_paired(self):
        report = diagnostics.parse_text("\n".join([
            "phase25 stage=listen result=READY",
            SUCCESS, TIMING, REFUSAL, TIMING,
        ]))
        self.assertEqual(report.errors, [])
        self.assertEqual(len(report.records), 2)
        self.assertEqual(report.records[0].result, diagnostics.SUCCESS)
        self.assertEqual(report.records[0].timing.total, 6233)
        self.assertEqual(report.records[1].step, "tokenize")
        self.assertEqual(report.lifecycle, 1)

    def test_dual_failure_keeps_both_categories_and_retires(self):
        report = diagnostics.parse_text(DUAL + "\n" + TIMING)
        self.assertEqual(report.errors, [])
        record = report.records[0]
        self.assertEqual(record.reason, "frame")
        self.assertEqual(record.cleanup_reason, "recovery_required")
        self.assertTrue(record.retires)
        explanation = " ".join(diagnostics.explain(record))
        self.assertIn("Both categories are kept", explanation)
        self.assertIn("Retire the backend", explanation)
        self.assertEqual(len(report.retirements), 1)

    def test_ordinary_refusal_does_not_retire(self):
        report = diagnostics.parse_text(REFUSAL + "\n" + TIMING)
        self.assertFalse(report.records[0].retires)
        self.assertIn("Continue only if cleanup completed",
                      " ".join(diagnostics.explain(report.records[0])))
        self.assertIn("No recorded failure requires retirement",
                      diagnostics.text_report(report))

    def test_success_explanation_reports_cleanup(self):
        text = " ".join(diagnostics.explain(diagnostics.parse_text(
            SUCCESS + "\n" + TIMING).records[0]))
        self.assertIn("confirmed model cleanup", text)
        self.assertIn("slowest phase generation at 5000 ms", text)

    def test_unknown_or_extra_fields_are_rejected(self):
        cases = [
            "phase25 stage=request result=REFUSED step=tokenize reason=private",
            "phase25 stage=request result=REFUSED step=private reason=frame",
            REFUSAL + " extra=private",
            REFUSAL + " cleanup_reason=process cleanup_reason=process",
            "phase25 stage=request timings_ms auth=1 auth=2 total=3",
            "phase25 stage=request timings_ms private=1 total=1",
            "phase25 stage=request timings_ms auth=1",
            "phase25 stage=request timings_ms auth=9 total=1",
            "phase25 stage=request timings_ms auth=x total=1",
            "phase25 stage=request result=PRIVATE",
            "phase25 stage=private result=PASS",
        ]
        for line in cases:
            with self.subTest(line=line):
                report = diagnostics.parse_text(line)
                self.assertTrue(report.errors)

    def test_negative_and_non_numeric_values_are_rejected(self):
        for value in ["-1", "1.5", "0x10", "1_000", ""]:
            with self.subTest(value=value):
                report = diagnostics.parse_text(
                    f"phase25 stage=request timings_ms auth={value} total=1")
                self.assertTrue(report.errors)

    def test_large_and_zero_values_are_accepted(self):
        large = 999_999_999_999
        report = diagnostics.parse_text(
            SUCCESS + "\n" +
            f"phase25 stage=request timings_ms auth=0 generation={large} cleanup=0 total={large}")
        self.assertEqual(report.errors, [])
        self.assertEqual(report.records[0].timing.values["generation"], large)
        self.assertEqual(report.records[0].timing.values["cleanup"], 0)

    def test_more_timing_records_than_results_are_rejected(self):
        report = diagnostics.parse_text(SUCCESS + "\n" + TIMING + "\n" + TIMING)
        self.assertTrue(report.errors)
        self.assertIn("no request result", report.errors[0][1])

    def test_success_result_rejects_extra_fields(self):
        report = diagnostics.parse_text(SUCCESS + " extra=1")
        self.assertTrue(report.errors)

    def test_oversized_line_is_rejected(self):
        report = diagnostics.parse_text("phase25 stage=request result=" + "x" * 5000)
        self.assertTrue(report.errors)
        self.assertIn("size limit", report.errors[0][1])

    def test_json_fields_have_stable_types(self):
        data = diagnostics.json_report(diagnostics.parse_text(DUAL + "\n" + TIMING))
        self.assertEqual(data["version"], diagnostics.JSON_VERSION)
        self.assertIsInstance(data["records"], list)
        record = data["records"][0]
        self.assertIsInstance(record["line"], int)
        self.assertIsInstance(record["result"], str)
        self.assertIsInstance(record["retires"], bool)
        self.assertIsInstance(record["timing"]["phases"], dict)
        self.assertIsInstance(record["timing"]["total"], int)
        self.assertIsInstance(record["explanation"], list)
        self.assertIsInstance(data["errors"], list)

    def test_missing_pairs_are_rejected(self):
        for text in [SUCCESS, SUCCESS + "\n" + REFUSAL, TIMING + "\n" + SUCCESS]:
            with self.subTest(text=text):
                self.assertTrue(diagnostics.parse_text(text).errors)
        orphan = diagnostics.parse_text(TIMING)
        self.assertIn("no request result", orphan.errors[0][1])

    def test_errors_do_not_echo_private_text(self):
        secret = "PRIVATE_FIXTURE_SENTINEL"
        report = diagnostics.parse_text(
            f"phase25 stage=request result=REFUSED step=tokenize reason={secret}\n"
            f"phase25 stage=listen result={secret}")
        self.assertTrue(report.errors)
        rendered = diagnostics.text_report(report) + repr(diagnostics.json_report(report))
        self.assertNotIn(secret, rendered)

    def test_json_report_has_explanations(self):
        data = diagnostics.json_report(diagnostics.parse_text(DUAL + "\n" + TIMING))
        self.assertEqual(data["records"][0]["cleanup_reason"], "recovery_required")
        self.assertTrue(data["records"][0]["retires"])
        self.assertTrue(data["records"][0]["explanation"])

    def test_lifecycle_output_is_not_a_request_record(self):
        report = diagnostics.parse_text(
            "phase25 stage=app_listener result=READY\n"
            "phase25 stage=route result=pingSimulated\n"
            "phase23 stage=mock_fixture_cleanup result=PASS\n"
            "PASS simulated conversation\n"
            "exit=0")
        self.assertEqual(report.records, [])
        self.assertEqual(report.errors, [])
        self.assertEqual(report.lifecycle, 3)


if __name__ == "__main__":
    unittest.main(verbosity=2)
