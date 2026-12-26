#!/usr/bin/env python3
"""Parse and explain privacy-safe Phase 2.5 request records.

The input is the fixed output of the pilot handler and its signed mock. The
tool reads only allowlisted field names, numbers and lifecycle labels. It
never opens Messages data, a model file or a private stage. A malformed or
ambiguous record is an error. Errors name the line number only, so the tool
does not echo request data.

Usage:
    python3 -B pilot-diagnostics.py [--json] [--strict] [LOG ...]

With no file, reads standard input. Exit 2 on a malformed record, else 0.
"""
import argparse
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

PREFIX = "phase25 stage=request "
SUCCESS = "CLEANUP_AND_RESPONSE_PASS"
JSON_VERSION = 1
MAX_LINE = 4096

STEPS = {
    "configure": "peer socket configuration",
    "authenticate": "mutual peer authentication",
    "readFrame": "request frame read",
    "validateContext": "context envelope validation",
    "pressureQuery": "kernel memory-pressure read",
    "pressureGate": "memory-pressure admission",
    "admission": "runtime directory admission",
    "guardianLaunch": "guardian start",
    "guardianHandshake": "guardian identity and key handshake",
    "modelStartup": "model health and key rejection probes",
    "tokenize": "tokenizer call and token bounds",
    "completion": "completion request",
    "validateAnswer": "completion response and answer validation",
    "cleanup": "model teardown and runtime directory removal",
    "encodeReply": "reply byte cap and encoding",
    "writeReply": "authenticated reply write",
}

REASONS = {
    "audit_token": "the peer audit token was unavailable",
    "peer_code": "the peer code object was unavailable",
    "signature": "the peer code hash did not match the pin",
    "pin": "the expected code hash was malformed",
    "peer": "the peer UID or process did not match",
    "timeout": "a monotonic deadline expired",
    "frame": "a frame or token payload was invalid",
    "socket": "a socket operation failed",
    "path": "a path, type, owner or mode check failed",
    "process": "a guardian, model or pressure operation failed",
    "recovery_required": "cleanup failed and the backend must retire",
    "invalid_response": "the model response had an invalid status or body",
    "response_size": "the reply exceeded the 96-byte wire limit",
    "decode": "a JSON decode failed",
    "encode": "a JSON encode failed",
    "other": "an unclassified error; do not retry",
}

PHASES = ["auth", "request", "admission", "guardian", "handshake", "ready",
          "tokenize", "generation", "cleanup", "encode", "write"]

RETIRE = "recovery_required"

_STEP = rf"({'|'.join(STEPS)})"
_REASON = rf"({'|'.join(REASONS)})"
_REFUSAL = re.compile(rf"result=REFUSED step={_STEP} reason={_REASON}(?: cleanup_reason={_REASON})?$")
_TIMING = re.compile(rf"timings_ms( (?:{'|'.join(PHASES)})=[0-9]+)+ total=[0-9]+$")
_LIFECYCLE = re.compile(r"^phase25 stage=(listen|backend|route|on_disk_runner_pin|app_listener) result=[A-Za-z_]+$")
_OTHER_LOG = re.compile(r"^(phase23|phase22) [a-z_=A-Za-z0-9 .]+$")


@dataclass
class Timing:
    values: dict = field(default_factory=dict)
    total: int = 0


@dataclass
class Record:
    line: int
    result: str
    step: str = ""
    reason: str = ""
    cleanup_reason: str = ""
    timing: Timing = None

    @property
    def retires(self):
        return RETIRE in (self.reason, self.cleanup_reason)


@dataclass
class Report:
    records: list = field(default_factory=list)
    errors: list = field(default_factory=list)
    lifecycle: int = 0

    @property
    def refusals(self):
        return [record for record in self.records if record.result != SUCCESS]

    @property
    def retirements(self):
        return [record for record in self.records if record.retires]


def parse_timing(body):
    values = {}
    total = None
    for field_text in body.split()[1:]:
        name, _, number = field_text.partition("=")
        value = int(number)
        if name == "total":
            total = value
        elif name in values:
            return None, f"duplicate timing field {name}"
        else:
            values[name] = value
    if total is None:
        return None, "timing record has no total"
    if values and total < max(values.values()):
        return None, "total is smaller than a phase duration"
    return Timing(values, total), ""


def parse_text(text):
    report = Report()
    pending = None
    for number, raw in enumerate(text.splitlines(), 1):
        if len(raw) > MAX_LINE:
            report.errors.append((number, "line exceeds the size limit"))
            continue
        line = raw.strip()
        if not line:
            continue
        if line.startswith(PREFIX):
            body = line[len(PREFIX):]
            if body == f"result={SUCCESS}":
                if pending:
                    report.errors.append((pending.line, "request result has no timing record"))
                pending = Record(number, SUCCESS)
            elif body.startswith("result=REFUSED "):
                if pending:
                    report.errors.append((pending.line, "request result has no timing record"))
                match = _REFUSAL.fullmatch(body)
                if not match:
                    report.errors.append((number, "refusal record has an unknown or extra field"))
                    pending = None
                    continue
                pending = Record(number, "REFUSED", match.group(1), match.group(2),
                                 match.group(3) or "")
            elif body.startswith("timings_ms "):
                match = _TIMING.fullmatch(body)
                if not match:
                    report.errors.append((number, "timing record has an unknown or extra field"))
                    continue
                timing, error = parse_timing(body)
                if error:
                    report.errors.append((number, error))
                    continue
                if pending is None:
                    report.errors.append((number, "timing record has no request result"))
                    continue
                pending.timing = timing
                report.records.append(pending)
                pending = None
            else:
                report.errors.append((number, "request record has an unknown result"))
                pending = None
        elif _LIFECYCLE.fullmatch(line):
            report.lifecycle += 1
        elif line.startswith("phase25 "):
            report.errors.append((number, "unknown phase25 record"))
        elif _OTHER_LOG.fullmatch(line):
            report.lifecycle += 1
        # Other program output is not a diagnostic record.
    if pending:
        report.errors.append((pending.line, "request result has no timing record"))
    return report


def explain(record):
    """Return plain sentences for one parsed record. No request data is used."""
    lines = []
    if record.result == SUCCESS:
        lines.append("Success. The handler confirmed model cleanup before the reply.")
    else:
        lines.append(f"Refusal at step {record.step}: {STEPS[record.step]} failed.")
        lines.append(f"Reason {record.reason}: {REASONS[record.reason]}.")
        if record.cleanup_reason:
            lines.append(f"Cleanup also failed ({record.cleanup_reason}: "
                         f"{REASONS[record.cleanup_reason]}). Both categories are kept.")
        if record.retires:
            lines.append("Retire the backend. A recovery-required failure is present.")
        else:
            lines.append("Do not retry this request. Continue only if cleanup completed.")
    if record.timing is None:
        lines.append("No timing record. Treat the duration as unknown.")
    else:
        timing = record.timing
        slowest = max(timing.values.items(), key=lambda item: item[1])
        present = " ".join(f"{name}={timing.values[name]}"
                           for name in PHASES if name in timing.values)
        lines.append(f"Timing: total {timing.total} ms; slowest phase {slowest[0]} "
                     f"at {slowest[1]} ms.")
        lines.append(f"Phases present: {present}.")
    return lines


def summary(report):
    results = {SUCCESS: 0, "REFUSED": 0}
    steps = {}
    reasons = {}
    for record in report.records:
        results[record.result] = results.get(record.result, 0) + 1
        if record.result != SUCCESS:
            steps[record.step] = steps.get(record.step, 0) + 1
            reasons[record.reason] = reasons.get(record.reason, 0) + 1
            if record.cleanup_reason:
                reasons[record.cleanup_reason] = reasons.get(record.cleanup_reason, 0) + 1
    return results, steps, reasons


def text_report(report, strict=False, brief=False):
    results, steps, reasons = summary(report)
    lines = ["Phase 2.5 diagnostic report",
             f"Records: {len(report.records)} "
             f"({results[SUCCESS]} success, {results['REFUSED']} refusal)",
             f"Retirements required: {len(report.retirements)}",
             f"Lifecycle lines ignored: {report.lifecycle}"]
    for index, record in ([] if brief else enumerate(report.records, 1)):
        label = "SUCCESS" if record.result == SUCCESS else \
            f"REFUSED step={record.step} reason={record.reason}"
        if record.cleanup_reason:
            label += f" cleanup_reason={record.cleanup_reason}"
        lines.append("")
        lines.append(f"{index}. line {record.line}: {label}")
        lines.extend("   " + sentence for sentence in explain(record))
    if steps:
        lines.append("")
        lines.append("Refusals by step: " +
                     ", ".join(f"{name}={count}" for name, count in sorted(steps.items())))
        lines.append("Categories: " +
                     ", ".join(f"{name}={count}" for name, count in sorted(reasons.items())))
    if report.retirements:
        lines.append("Retire the backend for the recorded recovery-required failure.")
    elif report.records:
        lines.append("No recorded failure requires retirement.")
    if report.errors:
        lines.append("")
        lines.append("Malformed records:")
        lines.extend(f"   line {number}: {message}" for number, message in report.errors)
    elif strict:
        lines.append("")
        lines.append("All request records are well formed and paired.")
    return "\n".join(lines)


def json_report(report):
    return {
        "version": JSON_VERSION,
        "records": [{
            "line": record.line,
            "result": record.result,
            "step": record.step,
            "reason": record.reason,
            "cleanup_reason": record.cleanup_reason,
            "retires": record.retires,
            "timing": None if record.timing is None else {
                "phases": record.timing.values,
                "total": record.timing.total,
            },
            "explanation": explain(record),
        } for record in report.records],
        "lifecycle": report.lifecycle,
        "errors": [{"line": number, "message": message}
                   for number, message in report.errors],
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="*", help="log files; default is standard input")
    parser.add_argument("--json", action="store_true", help="write a JSON report")
    parser.add_argument("--strict", action="store_true",
                        help="say that all request records are well formed")
    parser.add_argument("--summary", action="store_true",
                        help="omit the explanation of each record")
    args = parser.parse_args(argv)
    text = ""
    for name in args.files or ["-"]:
        if name == "-":
            try:
                text += sys.stdin.read()
            except (OSError, UnicodeDecodeError):
                print("Cannot read the log input.", file=sys.stderr)
                return 2
        else:
            try:
                text += Path(name).read_text(encoding="utf-8")
            except UnicodeDecodeError:
                print("Cannot read a log file: invalid UTF-8.", file=sys.stderr)
                return 2
            except OSError as error:
                print(f"Cannot read a log file: {error.strerror}", file=sys.stderr)
                return 2
    report = parse_text(text)
    if args.json:
        print(json.dumps(json_report(report), indent=2))
    else:
        print(text_report(report, strict=args.strict, brief=args.summary))
    return 2 if report.errors else 0


if __name__ == "__main__":
    sys.exit(main())
