#!/usr/bin/env python3
"""Build a Phase 2.5 readiness report from offline sources and logs.

The report separates three levels:

- Static readiness: the reviewed constants and record formats in this checkout.
- Simulation readiness: static readiness plus a supplied log with evidence of
  at least one successful request and at least one refusal, all well formed.
- Live deployment readiness: always blocked by the listed external gates.

The tool does not start a job, connect to Messages, load a model or change a
permission. It does not report simulation success without a sufficient log.

Usage:
    python3 -B pilot-readiness.py [--log FILE ...] [--markdown FILE]

Exit 0 only when static checks pass and the simulation evidence is sufficient.
"""
import argparse
import importlib.util
import json
import pathlib
import re
import sys

QUALIFICATION = pathlib.Path(__file__).resolve().parent

def load_parser():
    spec = importlib.util.spec_from_file_location(
        "pilot_diagnostics", QUALIFICATION / "pilot-diagnostics.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

diagnostics = load_parser()

CHECKS = []

def check(name, ok, detail=""):
    CHECKS.append({"name": name, "ok": bool(ok), "detail": detail})

def source(name):
    for folder in (QUALIFICATION, QUALIFICATION.parent):
        path = folder / name
        if path.is_file():
            return path.read_text()
    raise FileNotFoundError(name)

def constant(text, name):
    match = re.search(rf"static let {name}\s*=\s*([0-9_]+)", text)
    return int(match.group(1).replace("_", "")) if match else None

def block(text, start, end="\n}"):
    begin = text.find(start)
    if begin < 0:
        return ""
    finish = text.find(end, begin)
    return text[begin:finish if finish >= 0 else len(text)]

def static_checks():
    CHECKS.clear()
    context = source("SyntheticConversationContext.swift")
    backend = source("PilotBackend.swift")
    export = source("export_sources.py")
    runbook = source("PHASE_2_5.md")

    stages = ("authenticationSeconds", "startupSeconds", "generationSeconds",
              "cleanupSeconds", "responseSeconds")
    budget = {name: constant(context, name) for name in ("callerSeconds", *stages)}
    margin = constant(context, "callerMarginSeconds")
    total = sum(budget[name] for name in stages if budget[name]) + (margin or 0)
    check("deadlines add up to the caller budget",
          None not in budget.values() and margin is not None and total == budget["callerSeconds"],
          f"{budget} margin={margin} sum={total}")

    limits = {name: constant(context, name) for name in (
        "textBytes", "historyBytes", "maxExchanges", "inputTokens", "replyBytes")}
    check("conversation limits are unchanged",
          limits == {"textBytes": 1024, "historyBytes": 4096, "maxExchanges": 4,
                     "inputTokens": 768, "replyBytes": 96},
          str(limits))

    steps = block(backend, "enum Step: String {")
    missing = [step for step in diagnostics.STEPS if not re.search(rf"\b{step}\b", steps)]
    check("all diagnostic steps exist in the handler", not missing,
          "missing=" + ",".join(missing))

    phases = re.findall(r'\("([a-z]+)",', block(backend, "private static let phases"))
    check("timing phases match the documented order", phases == diagnostics.PHASES,
          "order=" + ",".join(phases))

    categories = re.findall(r'return "([a-z_]+)"', block(backend, "static func category(of error"))
    unknown = sorted(set(categories) - set(diagnostics.REASONS))
    unused = sorted(set(diagnostics.REASONS) - set(categories))
    check("failure categories match the parser", not unknown and not unused,
          f"unknown={unknown} unused={unused}")

    check("four accepted connections with separate idle windows",
          "for connection in 0..<4" in backend and
          "connection == 0 ? 900 : 300" in backend,
          "four connections, 900 then 300 seconds")

    filters = [line for line in runbook.splitlines()
               if line.startswith("/usr/bin/grep -E '^phase25 stage=request ")]
    check("runbook has both strict log filters", len(filters) == 2, f"found={len(filters)}")

    revision = re.search(r'REVISION = "([a-f0-9]{40})"', export)
    check("inference sources use a pinned revision", revision is not None,
          "" if revision is None else revision.group(1))

    check("mock fixture covers recall and timeout branches",
          "Recall the fixture phrase." in export and "timeout-fixture" in export and
          '"[12,99]"' in export, "recall and timeout tokens present")

    scripts = ["test.sh", "test-pilot-diagnostics.sh", "test-pilot-diagnostics.py",
               "test-pilot-readiness.py", "pilot-diagnostics.py", "pilot-readiness.py",
               "pilot-offline.sh", "stage.sh", "PilotPipelineTests.swift",
               "OfflineConversationSimulator.swift", "pilot-console.sh",
               "test-pilot-console.sh"]
    absent = [name for name in scripts if not (QUALIFICATION / name).is_file()]
    check("offline suite files are present", not absent, "missing=" + ",".join(absent))

GATES = [
    ("Signed candidate for this commit",
     "The archived stage predates the timing and simulation changes. Build and review a new "
     "signed stage after the commit is approved."),
    ("UID 502 no-send preflight",
     "Grant Full Disk Access and Messages Automation to the exact new app, then require the "
     "three preflight passes. This needs the secondary account and explicit approval."),
    ("Fresh memory-pressure reading",
     "Require level 1 or 2 under UID 501 immediately before registration."),
    ("Temporary job registration",
     "Register only the exact reviewed job. Check READY, the server identity and both socket "
     "ACLs before a handoff."),
    ("One approved live PING",
     "Send one PING from the approved conversation. A PING does not test AI IPC."),
    ("One approved diagnostic ASK",
     "Send one short synthetic ASK. Require one answer, confirmed cleanup and the documented "
     "timing line. Live inference has never been measured end to end."),
]

REQUIRED_SUITES = ("diagnostics-parser", "readiness-parser", "dashboard-parser",
                   "orchestrator-parser", "console", "route-suites", "signed-mock",
                   "signed-log-parse")

def load_summary(path):
    """Read the orchestrator's machine-readable suite summary."""
    try:
        data = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
    except UnicodeDecodeError:
        return None, "summary is not valid UTF-8"
    except (OSError, json.JSONDecodeError) as error:
        return None, f"summary could not be read: {error.__class__.__name__}"
    suites = data.get("suites") if isinstance(data, dict) else None
    if not isinstance(suites, list):
        return None, "summary has no suites list"
    statuses = {}
    for entry in suites:
        if not isinstance(entry, dict) or not isinstance(entry.get("id"), str) \
                or entry.get("status") not in ("PASS", "FAIL", "SKIP"):
            return None, "summary has an invalid suite entry"
        statuses[entry["id"]] = entry["status"]
    failed = [name for name in REQUIRED_SUITES if statuses.get(name) != "PASS"]
    return {"suites": statuses, "failed": failed}, ""

def evidence(paths):
    rows = []
    for path in paths:
        try:
            data = pathlib.Path(path).read_bytes()
        except OSError as error:
            rows.append({"path": path, "read_error": error.strerror or "read failed"})
            continue
        try:
            text = data.decode("utf-8")
        except UnicodeDecodeError:
            rows.append({"path": path, "read_error": "invalid UTF-8"})
            continue
        row = {"path": path, "empty": not text.strip(), "records": 0, "success": 0,
               "refusal": 0, "retirements": 0, "steps": {}, "reasons": {}, "errors": []}
        if not row["empty"]:
            report = diagnostics.parse_text(text)
            results, steps, reasons = diagnostics.summary(report)
            row.update(records=len(report.records), success=results[diagnostics.SUCCESS],
                       refusal=results["REFUSED"], retirements=len(report.retirements),
                       steps=steps, reasons=reasons, errors=report.errors)
        rows.append(row)
    return rows

def assess(rows):
    problems = []
    readable = [row for row in rows if "read_error" not in row]
    totals = {"success": 0, "refusal": 0, "paired": 0}
    if not rows:
        problems.append("no diagnostic log was supplied")
    for index, row in enumerate(rows, 1):
        if "read_error" in row:
            problems.append(f"log {index}: could not be read")
            continue
        if row["empty"]:
            problems.append(f"log {index}: is empty")
            continue
        totals["success"] += row["success"]
        totals["refusal"] += row["refusal"]
        totals["paired"] += row["success"] + row["refusal"]
        if row["errors"]:
            problems.append(f"log {index}: malformed or unpaired records")
        if row["records"] == 0:
            problems.append(f"log {index}: no paired request record")
    if readable and totals["paired"]:
        if totals["success"] == 0:
            problems.append("no successful request record (no CLEANUP_AND_RESPONSE_PASS)")
        if totals["refusal"] == 0:
            problems.append("no refusal record (failure categories are not exercised)")
    return {"problems": problems, "totals": totals,
            "static": all(item["ok"] for item in CHECKS),
            "simulation": not problems, "supplied": bool(rows),
            "summary": None, "summary_error": "",
            "regression_state": "NOT ASSESSED"}

def regression_problems(outcome):
    problems = []
    if outcome.get("summary_error"):
        problems.append(outcome["summary_error"])
    if outcome.get("summary"):
        problems.extend(f"required suite {name} did not pass"
                        for name in outcome["summary"]["failed"])
    return problems

def regression_label(outcome):
    state = outcome["regression_state"]
    if state == "READY":
        return f"READY ({len(REQUIRED_SUITES)} required suites passed)"
    if state == "NOT READY" and outcome.get("summary"):
        return "NOT READY (failed: " + ", ".join(outcome["summary"]["failed"]) + ")"
    return state

def text_report(rows, outcome):
    lines = ["Phase 2.6 offline readiness report", "", "Static checks:"]
    lines.extend(f"  {'PASS' if item['ok'] else 'FAIL'}  {item['name']}"
                 + (f" ({item['detail']})" if item["detail"] else "")
                 for item in CHECKS)
    lines.extend(["", "Simulation evidence:"])
    if not rows:
        lines.append("  NOT ASSESSED  No diagnostic log was supplied.")
    for index, row in enumerate(rows, 1):
        if "read_error" in row:
            lines.append(f"  FAIL  log {index}: {row['read_error']}")
            continue
        if row["empty"]:
            lines.append(f"  FAIL  log {index}: the log is empty")
            continue
        paired = row["success"] + row["refusal"]
        lines.append(f"  {'PASS' if not row['errors'] and paired else 'FAIL'}  log {index}: "
                     f"{paired} paired records, {row['success']} success, "
                     f"{row['refusal']} refusal, {row['retirements']} retirement")
        if row["steps"]:
            lines.append("        steps: " + ", ".join(
                f"{name}={count}" for name, count in sorted(row["steps"].items())))
        if row["reasons"]:
            lines.append("        categories: " + ", ".join(
                f"{name}={count}" for name, count in sorted(row["reasons"].items())))
        for number, message in row["errors"]:
            lines.append(f"        line {number}: {message}")
    problems = outcome["problems"] + regression_problems(outcome)
    if problems:
        lines.extend(["", "Evidence problems:"])
        lines.extend(f"  - {problem}" for problem in problems)
    totals = outcome["totals"]
    lines.extend([
        "",
        "Readiness levels:",
        f"  STATIC: {'READY' if outcome['static'] else 'NOT READY'}",
        "  SIMULATION: " + (
            f"READY ({totals['paired']} paired records: {totals['success']} success, "
            f"{totals['refusal']} refusal)" if outcome["simulation"] else
            "NOT ASSESSED" if not outcome["supplied"] else "NOT READY"),
        "  REGRESSION SUITE: " + regression_label(outcome),
        f"  LIVE DEPLOYMENT: BLOCKED ({len(GATES)} gates)",
        "",
    ])
    if not outcome["static"]:
        verdict = "NOT READY. A static check failed."
    elif not outcome["supplied"]:
        verdict = ("STATIC READY ONLY. Supply a log from the offline suite to assess "
                   "simulation readiness. Live deployment is blocked.")
    elif not outcome["simulation"]:
        verdict = ("NOT READY. The supplied log does not prove simulation readiness. "
                   "Live deployment is blocked.")
    elif outcome["regression_state"] == "NOT ASSESSED":
        verdict = ("SIMULATION READY. Full-suite evidence is not supplied. "
                   "Live deployment is blocked.")
    elif outcome["regression_state"] != "READY":
        verdict = ("NOT READY. The regression suite has a failure or a missing suite. "
                   "Live deployment is blocked.")
    else:
        verdict = ("SIMULATION AND REGRESSION READY. Live deployment is blocked on the "
                   "gates above.")
    lines.append("Verdict: " + verdict)
    return "\n".join(lines)

def markdown_report(rows, outcome):
    lines = ["# Phase 2.6 offline readiness report", "", "## Static checks", "",
             "| Result | Check | Detail |", "| --- | --- | --- |"]
    for item in CHECKS:
        lines.append(f"| {'PASS' if item['ok'] else 'FAIL'} | {item['name']} | "
                     f"{item['detail']} |")
    lines.extend(["", "## Simulation evidence", ""])
    if not rows:
        lines.append("- NOT ASSESSED: no diagnostic log was supplied.")
    for index, row in enumerate(rows, 1):
        if "read_error" in row:
            lines.append(f"- FAIL log {index}: {row['read_error']}")
        elif row["empty"]:
            lines.append(f"- FAIL log {index}: the log is empty")
        else:
            paired = row["success"] + row["refusal"]
            lines.append(f"- {'PASS' if not row['errors'] and paired else 'FAIL'} "
                         f"log {index}: {paired} paired records, {row['success']} success, "
                         f"{row['refusal']} refusal, {row['retirements']} retirement")
            for number, message in row["errors"]:
                lines.append(f"  - line {number}: {message}")
    problems = outcome["problems"] + regression_problems(outcome)
    if problems:
        lines.extend(["", "Evidence problems:", ""])
        lines.extend(f"- {problem}" for problem in problems)
    totals = outcome["totals"]
    lines.extend([
        "", "## Readiness levels", "",
        f"- STATIC: {'READY' if outcome['static'] else 'NOT READY'}",
        "- SIMULATION: " + (
            f"READY ({totals['paired']} paired records: {totals['success']} success, "
            f"{totals['refusal']} refusal)" if outcome["simulation"] else
            "NOT ASSESSED" if not outcome["supplied"] else "NOT READY"),
        "- REGRESSION SUITE: " + regression_label(outcome),
        f"- LIVE DEPLOYMENT: BLOCKED ({len(GATES)} gates)",
        "", "## Deployment gates", "",
    ])
    lines.extend(f"- **BLOCKED** {name}: {reason}" for name, reason in GATES)
    if not outcome["static"]:
        verdict = "NOT READY. A static check failed."
    elif not outcome["supplied"]:
        verdict = ("STATIC READY ONLY. Supply a log from the offline suite to assess "
                   "simulation readiness. Live deployment is blocked.")
    elif not outcome["simulation"]:
        verdict = ("NOT READY. The supplied log does not prove simulation readiness. "
                   "Live deployment is blocked.")
    elif outcome["regression_state"] == "NOT ASSESSED":
        verdict = ("SIMULATION READY. Full-suite evidence is not supplied. "
                   "Live deployment is blocked.")
    elif outcome["regression_state"] != "READY":
        verdict = ("NOT READY. The regression suite has a failure or a missing suite. "
                   "Live deployment is blocked.")
    else:
        verdict = ("SIMULATION AND REGRESSION READY. Live deployment is blocked on the "
                   "gates above.")
    lines.extend(["", "Verdict: " + verdict])
    return "\n".join(lines)

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", action="append", default=[], metavar="FILE")
    parser.add_argument("--markdown", metavar="FILE")
    parser.add_argument("--summary", metavar="FILE",
                        help="orchestrator JSON with the required suite results")
    args = parser.parse_args(argv)
    static_checks()
    rows = evidence(args.log)
    outcome = assess(rows)
    if args.summary:
        summary, error = load_summary(args.summary)
        outcome["summary"] = summary
        outcome["summary_error"] = error
        outcome["regression_state"] = (
            "NOT READY" if error or (summary and summary["failed"]) else
            "READY" if summary else "NOT ASSESSED")
    output = markdown_report(rows, outcome) if args.markdown else text_report(rows, outcome)
    if args.markdown:
        pathlib.Path(args.markdown).write_text(output + "\n")
        print(output)
        print(f"\nWrote {args.markdown}")
    else:
        print(output)
    return 0 if (outcome["static"] and outcome["simulation"]
                 and outcome["regression_state"] == "READY") else 1

if __name__ == "__main__":
    sys.exit(main())
