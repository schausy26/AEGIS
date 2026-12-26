#!/usr/bin/env python3
"""Generate a dependency-free offline diagnostic dashboard.

Input is the orchestrator summary and one or more diagnostic logs. Output is a
single static HTML file with embedded CSS and no scripts, fonts or network
references. All text is escaped. Request prompts and replies are never read.

Usage:
    python3 -B pilot-dashboard.py --summary FILE --output FILE [--log FILE ...]
"""
import argparse
import datetime
import html
import importlib.util
import json
import pathlib
import sys

QUALIFICATION = pathlib.Path(__file__).resolve().parent

def load_parser():
    spec = importlib.util.spec_from_file_location(
        "pilot_diagnostics", QUALIFICATION / "pilot-diagnostics.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

diagnostics = load_parser()

STYLE = """
:root { color-scheme: dark; --bg:#0b0e13; --panel:#121722; --line:#243043;
        --text:#e6edf7; --muted:#8fa1bb; --cyan:#5fd4f2; --blue:#7aa7ff;
        --green:#56d58b; --amber:#f2b95f; --red:#f07f86; }
* { box-sizing: border-box; }
body { margin:0; background:var(--bg); color:var(--text);
       font:14px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
main { max-width: 1100px; margin: 0 auto; padding: 32px 20px 48px; }
h1 { font-size: 24px; letter-spacing: .02em; margin: 0; }
h2 { font-size: 15px; text-transform: uppercase; letter-spacing: .12em;
     color: var(--cyan); margin: 34px 0 12px; }
.sub { color: var(--muted); margin: 6px 0 0; }
.grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(150px,1fr));
        gap:10px; margin-top:16px; }
.card { background:var(--panel); border:1px solid var(--line); border-radius:8px;
        padding:12px 14px; }
.card .label { color:var(--muted); font-size:11px; text-transform:uppercase;
               letter-spacing:.08em; }
.card .value { font-size:16px; margin-top:4px; }
.pass { color:var(--green); } .fail { color:var(--red); }
.warn { color:var(--amber); } .unknown { color:var(--muted); } .info { color:var(--blue); }
table { width:100%; border-collapse:collapse; background:var(--panel);
        border:1px solid var(--line); border-radius:8px; overflow:hidden; }
th, td { text-align:left; padding:8px 10px; border-bottom:1px solid var(--line);
         vertical-align:top; font-size:13px; overflow-wrap:anywhere; }
tr.explain td { color:var(--muted); padding-top:2px; border-bottom:1px solid var(--line); }
th { color:var(--muted); font-size:11px; text-transform:uppercase; letter-spacing:.08em; }
tr:last-child td { border-bottom:none; }
.bar { background:#1a2231; height:8px; border-radius:4px; min-width:80px; }
.bar span { display:block; height:8px; border-radius:4px; background:var(--cyan); }
.muted { color:var(--muted); }
code { color:var(--blue); }
footer { margin-top:36px; color:var(--muted); font-size:12px; }
"""

def esc(value):
    return html.escape(str(value), quote=True)

def load_summary(path):
    try:
        data = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    return data if isinstance(data, dict) else None

def status_class(value):
    value = str(value).upper()
    if value in ("PASS", "READY"):
        return "pass"
    if value in ("FAIL", "NOT READY"):
        return "fail"
    if value in ("SKIP", "BLOCKED", "NOT ASSESSED", "UNKNOWN"):
        return "unknown"
    return "warn"

def status(value):
    text = esc(value if value not in (None, "") else "UNKNOWN")
    return f'<span class="{status_class(value)}">{text}</span>'

def collect_logs(paths):
    records, errors, sources = [], [], []
    for path in paths:
        try:
            data = pathlib.Path(path).read_bytes()
        except OSError:
            errors.append((path, "log could not be read"))
            continue
        try:
            text = data.decode("utf-8")
        except UnicodeDecodeError:
            errors.append((path, "invalid UTF-8"))
            continue
        report = diagnostics.parse_text(text)
        records.extend(report.records)
        errors.extend((path, f"line {number}: {message}") for number, message in report.errors)
        sources.append(path)
    return records, errors, sources

def check_totals(suites):
    known = [suite for suite in suites if isinstance(suite.get("checks"), int)]
    return {
        "executed": sum(suite["checks"] for suite in known),
        "passed": sum(suite["checks"] for suite in known if suite.get("status") == "PASS"),
        "failed": sum(suite["checks"] for suite in known if suite.get("status") == "FAIL"),
        "skipped": sum(suite["checks"] for suite in known if suite.get("status") == "SKIP"),
        "unknown": sum(1 for suite in suites if suite.get("checks") is None),
    }

def render_overview(summary, suites, records, errors):
    readiness = summary.get("readiness", {}) if isinstance(summary.get("readiness"), dict) else {}
    counts = {"PASS": 0, "FAIL": 0, "SKIP": 0, "NOT READY": 0}
    for suite in suites:
        key = suite.get("status", "SKIP")
        counts[key] = counts.get(key, 0) + 1
    checks = check_totals(suites)
    cards = [
        ("Checkpoint", esc(summary.get("checkpoint", "unavailable")), ""),
        ("Mode", esc(summary.get("mode", "unknown")), ""),
        ("Static readiness", status(readiness.get("static", "UNKNOWN")), ""),
        ("Simulation readiness", status(readiness.get("simulation", "UNKNOWN")), ""),
        ("Regression suite", status(readiness.get("regression", "UNKNOWN")), ""),
        ("Live deployment", status(readiness.get("live", "BLOCKED")), ""),
        ("Suites passed", str(counts.get("PASS", 0)), "pass"),
        ("Suites failed", str(counts.get("FAIL", 0)), "fail" if counts.get("FAIL") else ""),
        ("Suites skipped", str(counts.get("SKIP", 0)), "unknown"),
        ("Suites not ready", str(counts.get("NOT READY", 0)),
         "warn" if counts.get("NOT READY") else ""),
        ("Checks executed", str(checks["executed"]), ""),
        ("Checks in passed suites", str(checks["passed"]), "pass"),
        ("Checks in failed suites", str(checks["failed"]),
         "fail" if checks["failed"] else ""),
        ("Suites without check counts", str(checks["unknown"]),
         "unknown" if checks["unknown"] else ""),
        ("Request records", str(len(records)), ""),
        ("Parse errors", str(len(errors)), "fail" if errors else ""),
        ("Last verified", esc(summary.get("finished", "unavailable")), ""),
    ]
    body = "".join(
        f'<div class="card"><div class="label">{esc(label)}</div>'
        f'<div class="value {css}">{value}</div></div>'
        for label, value, css in cards)
    return f'<section><h2>Overview</h2><div class="grid">{body}</div></section>'

def render_suites(suites):
    if not suites:
        return ('<section><h2>Regression suites</h2>'
                '<p class="muted">No suite results were supplied.</p></section>')
    rows = "".join(
        f"<tr><td><code>{esc(suite.get('id', 'unknown'))}</code></td>"
        f"<td>{status(suite.get('status', 'SKIP'))}</td>"
        f"<td>{esc(suite.get('checks') if suite.get('checks') is not None else 'unknown')}</td>"
        f"<td>{esc(suite.get('duration_s', '—'))}</td>"
        f"<td>{esc(suite.get('detail', ''))}</td></tr>"
        for suite in suites)
    return ('<section><h2>Regression suites</h2><table>'
            '<tr><th>Suite</th><th>Status</th><th>Checks</th><th>Seconds</th>'
            '<th>Detail</th></tr>' + rows + '</table></section>')

def render_errors(errors):
    if not errors:
        return ""
    rows = "".join(
        f"<tr><td>log {index}</td><td>{esc(message)}</td></tr>"
        for index, (_path, message) in enumerate(errors, 1))
    return ('<section><h2>Evidence integrity</h2><table>'
            '<tr><th>Source</th><th>Problem</th></tr>' + rows + '</table></section>')

def render_conversation(summary, records):
    conversation = summary.get("conversation", {}) if isinstance(summary.get("conversation"), dict) else {}
    successes = sum(1 for record in records if record.result == diagnostics.SUCCESS)
    refusals = len(records) - successes

    def number(name):
        value = conversation.get(name)
        return esc(value) if isinstance(value, int) else "UNAVAILABLE"

    def exercised(name):
        value = conversation.get(name)
        if value is True:
            return status("PASS")
        if value is False:
            return status("FAIL")
        return status("UNKNOWN")

    values = [
        ("Synthetic commands", number("commands")),
        ("PING", number("pings")),
        ("ASK", number("asks")),
        ("Simulated replies", number("replies")),
        ("Reset commands", number("resets")),
        ("Replay refusals", number("replay_refusals")),
        ("Recall fixture", exercised("recall")),
        ("Recall after reset", exercised("post_reset_recall")),
        ("Retained exchanges", number("retained")),
        ("Evicted exchanges", number("evictions")),
        ("Success records", esc(successes)),
        ("Refusal records", esc(refusals)),
    ]
    cards = "".join(
        f'<div class="card"><div class="label">{esc(name)}</div>'
        f'<div class="value">{value}</div></div>' for name, value in values)
    return ('<section><h2>Conversation simulation</h2><div class="grid">' + cards +
            '</div><p class="muted">Counts come from the console demo session and the '
            'signed handler log. Recall and eviction come from executed console '
            'assertions. No prompts or replies are shown.</p></section>')

PHASE_ORDER = diagnostics.PHASES

def phase_totals(records, success):
    totals = {phase: 0 for phase in PHASE_ORDER}
    present = {phase: 0 for phase in PHASE_ORDER}
    for record in records:
        if not record.timing or (record.result == diagnostics.SUCCESS) != success:
            continue
        for phase, value in record.timing.values.items():
            totals[phase] += value
            present[phase] += 1
    return totals, present

def render_timings(records):
    success_totals, success_present = phase_totals(records, True)
    refusal_totals, refusal_present = phase_totals(records, False)
    peak = max([success_totals[p] + refusal_totals[p] for p in PHASE_ORDER], default=0)
    rows = []
    for phase in PHASE_ORDER:
        combined = success_totals[phase] + refusal_totals[phase]
        width = 0 if peak == 0 else max(1, round(combined * 100 / peak))
        success = "—" if success_present[phase] == 0 else str(success_totals[phase])
        refusal = "—" if refusal_present[phase] == 0 else str(refusal_totals[phase])
        rows.append(
            f"<tr><td><code>{esc(phase)}</code></td>"
            f"<td>{esc(success)}</td><td>{success_present[phase]}</td>"
            f"<td>{esc(refusal)}</td><td>{refusal_present[phase]}</td>"
            f'<td><div class="bar"><span style="width:{width}%"></span></div></td></tr>')
    return ('<section><h2>Phase timings</h2>'
            '<p class="muted">Synthetic milliseconds from signed mock records. '
            'Successful and refused requests are separate. A dash means the phase '
            'was not reached. Zero is a measured value.</p>'
            '<table><tr><th>Phase</th><th>Success ms</th><th>Success records</th>'
            '<th>Refusal ms</th><th>Refusal records</th><th>Combined</th></tr>'
            + "".join(rows) + '</table></section>')

def investigation(record):
    if record.cleanup_reason == "recovery_required":
        return "Review backend retirement and the cleanup failure category."
    if record.step in ("pressureQuery", "pressureGate"):
        return "Check the memory-pressure reading and the admission policy."
    if record.step == "authenticate":
        return "Check the staged pin, CDHash and peer identity."
    if record.reason == "timeout":
        return "Check the deadline budget and the measured generation phase."
    if record.step == "encodeReply":
        return "Check the reply byte cap and the fixture response size."
    if record.step == "tokenize":
        return "Check the tokenizer output and frame validation."
    return "Repeat the synthetic case and compare the paired timing record."

def render_failures(records):
    refusals = [record for record in records if record.result != diagnostics.SUCCESS]
    if not refusals:
        return ('<section><h2>Failure analysis</h2>'
                '<p class="muted">No refusal records were supplied.</p></section>')
    rows = "".join(
        f"<tr><td><code>{esc(record.step)}</code></td>"
        f"<td>{esc(record.reason)}</td><td>{esc(record.cleanup_reason or '—')}</td>"
        f"<td class=\"{'warn' if record.retires else 'muted'}\">"
        f"{'REQUIRED' if record.retires else 'no'}</td></tr>"
        f'<tr class="explain"><td colspan="4">'
        f"{esc(' '.join(diagnostics.explain(record)))}<br>"
        f"Investigation: {esc(investigation(record))}</td></tr>"
        for record in refusals[:10])
    return ('<section><h2>Failure analysis</h2><table>'
            '<tr><th>Step</th><th>Reason</th><th>Cleanup</th><th>Retire</th></tr>'
            + rows + '</table>'
            '<p class="muted">Explanations use the documented categories only. '
            'No root cause is claimed beyond the recorded step and reason.</p></section>')

def render_checklist(summary, records, errors):
    readiness = summary.get("readiness", {}) if isinstance(summary.get("readiness"), dict) else {}
    suites = summary.get("suites", []) if isinstance(summary.get("suites"), list) else []
    by_id = {suite.get("id"): suite.get("status") for suite in suites if isinstance(suite, dict)}

    def suite(name):
        return by_id.get(name, "UNKNOWN")

    reasons = {record.reason for record in records if record.result != diagnostics.SUCCESS}
    phases = {phase for record in records if record.timing for phase in record.timing.values}
    cleanup_failures = [record for record in records if record.cleanup_reason]
    test_suites = [suite for suite in suites if suite.get("id") != "readiness-report"]
    if any(suite.get("status") == "FAIL" for suite in test_suites):
        regression = "FAIL"
    elif test_suites and all(suite.get("status") == "PASS" for suite in test_suites):
        regression = "PASS"
    else:
        regression = "UNKNOWN"
    if cleanup_failures:
        cleanup_handling = ("PASS" if all(record.retires for record in cleanup_failures)
                            else "FAIL")
    else:
        cleanup_handling = "NOT EXERCISED"
    rows = [
        ("Source verification", readiness.get("static", "UNKNOWN")),
        ("Offline regression results", regression),
        ("Synthetic conversation verification", readiness.get("simulation", "UNKNOWN")),
        ("Replay verification", suite("console")),
        ("Authentication verification", "PASS" if "signature" in reasons else "UNKNOWN"),
        ("Deadline verification", "PASS" if "timeout" in reasons else "UNKNOWN"),
        ("Cleanup verification", "PASS" if "cleanup" in phases else "UNKNOWN"),
        ("Cleanup failure handling", cleanup_handling),
        ("Signed candidate status", "BLOCKED"),
        ("Privacy preflight status", "BLOCKED"),
        ("Production listener status", "UNKNOWN"),
        ("Live inference status", "BLOCKED"),
    ]
    table = "".join(
        f"<tr><td>{esc(name)}</td><td>{status(value)}</td></tr>" for name, value in rows)
    note = ('<p class="muted">Simulation success does not establish live readiness. '
            'BLOCKED and UNKNOWN values need separate authorization and current evidence.</p>')
    if cleanup_failures:
        note += (f'<p class="muted">{len(cleanup_failures)} cleanup failure record(s) '
                 'were supplied. Check the retirement flag and the recovery category. '
                 'A recorded cleanup failure is not a clean cleanup result.</p>')
    if errors:
        note += ('<p class="fail">Evidence integrity: the supplied logs had '
                 f'{len(errors)} error(s). See the suite table and readiness report.</p>')
    return ('<section><h2>Readiness checklist</h2><table>'
            '<tr><th>Check</th><th>Status</th></tr>' + table + '</table>' + note + '</section>')

def render(summary, records, errors, sources):
    suites = summary.get("suites", []) if isinstance(summary.get("suites"), list) else []
    evidence = (f"{len(sources)} diagnostic log(s) supplied" if sources
                else "no logs supplied")
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>AEGIS offline diagnostic dashboard</title>
<style>{STYLE}</style></head>
<body><main>
<h1>AEGIS · Offline diagnostic dashboard</h1>
<p class="sub">Phase 2.6 · generated {esc(datetime.datetime.now().isoformat(timespec="seconds"))}</p>
<p class="sub">Evidence: {evidence}</p>
{render_overview(summary, suites, records, errors)}
{render_errors(errors)}
{render_suites(suites)}
{render_conversation(summary, records)}
{render_timings(records)}
{render_failures(records)}
{render_checklist(summary, records, errors)}
<footer>Static report. No scripts, fonts, trackers or network access.
Simulation evidence only. Live deployment stays blocked.</footer>
</main></body></html>
"""

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--log", action="append", default=[])
    args = parser.parse_args(argv)
    summary = load_summary(args.summary)
    if summary is None:
        print("Cannot read the summary JSON.", file=sys.stderr)
        return 2
    records, errors, sources = collect_logs(args.log)
    path = pathlib.Path(args.output)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(render(summary, records, errors, sources), encoding="utf-8")
    print(f"Wrote {path}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
