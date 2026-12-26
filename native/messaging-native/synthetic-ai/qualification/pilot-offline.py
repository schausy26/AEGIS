#!/usr/bin/env python3
"""Offline Phase 2.6 test orchestrator.

Runs only local deterministic checks. No Messages access, model execution,
download, installation, launchd registration, deployment or production change.

Modes:
    --full (default)     all suites, including the signed mock suite
    --quick              fast checks without the signed mock suite
    --diagnostics-only   parser and readiness checks only
    --console-tests      console and route suites only
    --report-only        regenerate the report from the latest run

Each run writes a fresh directory under .build/pilot-runs/ with one log per
suite and summary.json / summary.md. A failed suite stays visible as FAIL.
Exit codes: 0 complete or intentionally partial, 1 failure, 2 usage problem.
"""
import argparse
import datetime
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

QUALIFICATION = pathlib.Path(__file__).resolve().parent
ROOT = QUALIFICATION.parents[3]
PYTHON = "/usr/bin/python3"
BUILD = ROOT / ".build"
RUNS = BUILD / "pilot-runs"
LATEST = RUNS / "latest.txt"
REQUIRED = ("diagnostics-parser", "readiness-parser", "dashboard-parser",
            "orchestrator-parser", "console", "route-suites", "signed-mock",
            "signed-log-parse")
MODES = ("full", "quick", "diagnostics-only", "console-tests")
TIMEOUTS = {"signed-mock": 600, "console": 300, "route-suites": 240}

def suite_commands():
    return {
        "diagnostics-parser": [PYTHON, "-B", "test-pilot-diagnostics.py"],
        "readiness-parser": [PYTHON, "-B", "test-pilot-readiness.py"],
        "dashboard-parser": [PYTHON, "-B", "test-pilot-dashboard.py"],
        "orchestrator-parser": [PYTHON, "-B", "test-pilot-offline.py"],
        "console": ["/bin/sh", "test-pilot-console.sh"],
        "route-suites": ["/bin/sh", "../test.sh"],
        "signed-mock": ["/bin/sh", "test.sh"],
    }

def selection(mode):
    if mode == "quick":
        return ["diagnostics-parser", "readiness-parser", "dashboard-parser",
                "orchestrator-parser", "console", "route-suites"]
    if mode == "diagnostics-only":
        return ["diagnostics-parser", "readiness-parser", "dashboard-parser",
                "orchestrator-parser"]
    if mode == "console-tests":
        return ["console", "route-suites"]
    return ["diagnostics-parser", "readiness-parser", "dashboard-parser",
            "orchestrator-parser", "console", "route-suites", "signed-mock"]

def now():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")

def checkpoint():
    try:
        result = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--short", "HEAD"],
                                capture_output=True, text=True, timeout=10)
        if result.returncode == 0 and re.fullmatch(r"[0-9a-f]{4,40}", result.stdout.strip()):
            return result.stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        pass
    return "unavailable"

def count_checks(name, text):
    if name.endswith("-parser"):
        match = re.search(r"^Ran (\d+) tests?", text, re.MULTILINE)
        return int(match.group(1)) if match else None
    if name == "console":
        match = re.search(r"^checks=(\d+)$", text, re.MULTILINE)
        return int(match.group(1)) if match else None
    if name == "route-suites":
        return len(re.findall(r"^PASS", text, re.MULTILINE))
    if name == "signed-log-parse":
        return 1
    return None

def run_suite(name, command, log_path, timeout):
    started = datetime.datetime.now()
    with log_path.open("w", encoding="utf-8") as log:
        try:
            result = subprocess.run(command, cwd=QUALIFICATION, stdout=log,
                                    stderr=subprocess.STDOUT, timeout=timeout,
                                    env={**os.environ, "NO_COLOR": "1", "TERM": "dumb"})
            code = result.returncode
            detail = f"exit {code}" if code else "passed"
        except subprocess.TimeoutExpired:
            code = 124
            detail = f"timeout after {timeout}s"
        except OSError as error:
            code = 127
            detail = f"could not run: {error.strerror or 'start failed'}"
    duration = round((datetime.datetime.now() - started).total_seconds(), 1)
    text = log_path.read_text(encoding="utf-8", errors="replace")
    if code == 0:
        last = text.strip().splitlines()
        if last:
            detail = last[-1][:160]
    return {"id": name, "status": "PASS" if code == 0 else "FAIL",
            "duration_s": duration, "detail": detail, "checks": count_checks(name, text),
            "log": str(log_path)}

def console_demo(run_dir, suites):
    if not any(s["id"] == "console" and s["status"] == "PASS" for s in suites):
        return {"status": "SKIP", "detail": "console suite did not pass"}
    script = run_dir / "console-demo.txt"
    output = run_dir / "logs" / "console-demo.log"
    script.write_text("\n".join([
        "PING",
        "ASK Remember fixture phrase Aurora",
        "ASK Recall the fixture phrase.",
        "REPLAY",
        "RESET",
        "ASK Recall the fixture phrase.",
        "ASK one", "ASK two", "ASK three", "ASK four", "ASK five",
        "HISTORY", "STATUS", "QUIT", ""]))
    try:
        with output.open("w", encoding="utf-8") as log:
            result = subprocess.run(["/bin/sh", "pilot-console.sh", "--script", str(script)],
                                    cwd=QUALIFICATION, stdout=log, stderr=subprocess.STDOUT,
                                    timeout=300,
                                    env={**os.environ, "NO_COLOR": "1", "TERM": "dumb"})
    except (OSError, subprocess.TimeoutExpired) as error:
        return {"status": "FAIL", "detail": type(error).__name__}
    text = output.read_text(encoding="utf-8", errors="replace")
    match = re.search(r"^simulator stage=stop result=PASS (.*)$", text, re.MULTILINE)
    if result.returncode != 0 or not match:
        return {"status": "FAIL", "detail": "console demo did not stop cleanly"}
    values = dict(re.findall(r"(\w+)=(\d+)", match.group(1)))
    retained_match = re.search(r"^Committed conversation — (\d+) exchange", text, re.MULTILINE)
    retained = int(retained_match.group(1)) if retained_match else None
    return {"status": "PASS", "detail": "deterministic demo session",
            "commands": int(values.get("commands", 0)),
            "pings": int(values.get("pings", 0)),
            "asks": int(values.get("asks", 0)),
            "replies": int(values.get("replies", 0)),
            "resets": int(values.get("resets", 0)),
            "replay_refusals": int(values.get("replay_refusals", 0)),
            "retained": retained,
            "evictions": max(0, 5 - retained) if retained is not None else None,
            "recall": "SIMULATED REPLY: Aurora" in text,
            "post_reset_recall": "SIMULATED REPLY: No fixture phrase." in text}

def parse_levels(text):
    levels = {}
    for line in text.splitlines():
        line = line.strip().lstrip("-*").strip()
        if line.startswith("STATIC:"):
            levels["static"] = "READY" if "READY" in line else "NOT READY"
        elif line.startswith("SIMULATION:"):
            levels["simulation"] = ("READY" if line.startswith("SIMULATION: READY")
                                    else "NOT ASSESSED" if "NOT ASSESSED" in line
                                    else "NOT READY")
        elif line.startswith("REGRESSION SUITE:"):
            levels["regression"] = ("READY" if line.startswith("REGRESSION SUITE: READY")
                                    else "NOT ASSESSED" if "NOT ASSESSED" in line
                                    else "NOT READY")
        elif line.startswith("LIVE DEPLOYMENT:"):
            levels["live"] = "BLOCKED"
    return levels

def readiness_report(run_dir, summary, log_path):
    markdown = run_dir / "readiness.md"
    command = [PYTHON, "-B", "pilot-readiness.py", "--markdown", str(markdown),
               "--summary", str(run_dir / "summary.json")]
    if log_path and log_path.exists():
        command += ["--log", str(log_path)]
    result = subprocess.run(command, cwd=QUALIFICATION, capture_output=True, text=True,
                            timeout=120)
    (run_dir / "logs" / "readiness-report.log").write_text(
        result.stdout + result.stderr, encoding="utf-8")
    summary["readiness"] = parse_levels(result.stdout)
    return {"id": "readiness-report",
            "status": "PASS" if result.returncode == 0 else
                      "NOT READY" if result.returncode == 1 else "FAIL",
            "duration_s": 0, "checks": None,
            "detail": (summary["readiness"].get("simulation", "UNKNOWN")
                       + " simulation evidence"),
            "log": str(run_dir / "logs" / "readiness-report.log")}

def write_summary(run_dir, summary):
    (run_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n",
                                          encoding="utf-8")
    lines = [f"# AEGIS offline run {summary['run_id']}", "",
             f"- Mode: {summary['mode']}",
             f"- Checkpoint: {summary['checkpoint']}",
             f"- Started: {summary['started']}",
             f"- Finished: {summary.get('finished', 'incomplete')}",
             "- Live deployment: BLOCKED", "", "## Suites", "",
             "| Suite | Status | Checks | Seconds | Detail |",
             "| --- | --- | --- | --- | --- |"]
    for suite in summary["suites"]:
        lines.append(f"| {suite['id']} | {suite['status']} | "
                     f"{suite.get('checks', 'unknown')} | "
                     f"{suite.get('duration_s', '—')} | {suite.get('detail', '')} |")
    readiness = summary.get("readiness", {})
    lines += ["", "## Readiness", "",
              f"- Static: {readiness.get('static', 'UNKNOWN')}",
              f"- Simulation: {readiness.get('simulation', 'UNKNOWN')}",
              f"- Regression suite: {readiness.get('regression', 'UNKNOWN')}",
              f"- Live deployment: {readiness.get('live', 'BLOCKED')}", "",
              "Simulation evidence only. Live deployment requires separate approval.", ""]
    (run_dir / "summary.md").write_text("\n".join(lines), encoding="utf-8")

def render_dashboard(run_dir, summary, log_path):
    command = [PYTHON, "-B", "pilot-dashboard.py", "--summary", str(run_dir / "summary.json"),
               "--output", str(run_dir / "dashboard.html")]
    if log_path and log_path.exists():
        command += ["--log", str(log_path)]
    result = subprocess.run(command, cwd=QUALIFICATION, capture_output=True, text=True,
                            timeout=60)
    (run_dir / "logs" / "dashboard.log").write_text(result.stdout + result.stderr,
                                                    encoding="utf-8")
    return result.returncode == 0

def publish(run_dir):
    shutil.copyfile(run_dir / "summary.json", BUILD / "pilot-summary.json")
    shutil.copyfile(run_dir / "summary.md", BUILD / "pilot-summary.md")
    if (run_dir / "readiness.md").exists():
        shutil.copyfile(run_dir / "readiness.md", BUILD / "pilot-readiness.md")
    if (run_dir / "dashboard.html").exists():
        shutil.copyfile(run_dir / "dashboard.html", BUILD / "pilot-dashboard.html")
    latest_log = run_dir / "pilot.log"
    if latest_log.exists():
        shutil.copyfile(latest_log, BUILD / "pilot-offline.log")
    else:
        # Do not leave a previous full-run log where the latest run has none.
        stale = BUILD / "pilot-offline.log"
        if stale.exists():
            stale.unlink()
    LATEST.write_text(str(run_dir) + "\n", encoding="utf-8")

def final_status(suites, readiness):
    if any(suite["status"] == "FAIL" for suite in suites):
        return "FAIL"
    if any(suite["status"] == "NOT READY" for suite in suites):
        return "PARTIAL"
    if readiness.get("simulation") != "READY" or readiness.get("regression") != "READY":
        return "PARTIAL"
    if any(suite["status"] == "SKIP" for suite in suites):
        return "PARTIAL"
    return "PASS"

def execute(mode, run_id=None):
    stamp = datetime.datetime.now().strftime("%Y%m%dT%H%M%S")
    run_id = run_id or f"{stamp}-{os.getpid()}"
    run_dir = RUNS / f"run-{run_id}"
    (run_dir / "logs").mkdir(parents=True, exist_ok=True)
    summary = {"version": 1, "run_id": run_id, "mode": mode, "started": now(),
               "checkpoint": checkpoint(), "run_dir": str(run_dir), "suites": []}
    commands = suite_commands()
    for name in selection(mode):
        print(f"RUN {name}", flush=True)
        summary["suites"].append(
            run_suite(name, commands[name], run_dir / "logs" / f"{name}.log",
                      TIMEOUTS.get(name, 120)))
    for name in REQUIRED:
        if name not in {suite["id"] for suite in summary["suites"]}:
            summary["suites"].append({"id": name, "status": "SKIP", "duration_s": 0,
                                      "checks": 0, "detail": "not selected in this mode"})
    log_path = None
    if any(s["id"] == "signed-mock" and s["status"] == "PASS" for s in summary["suites"]):
        shutil.copyfile(run_dir / "logs" / "signed-mock.log", run_dir / "pilot.log")
        log_path = run_dir / "pilot.log"
        parser = subprocess.run([PYTHON, "-B", "pilot-diagnostics.py", "--strict",
                                 str(log_path)], cwd=QUALIFICATION, capture_output=True,
                                text=True, timeout=60)
        (run_dir / "logs" / "signed-log-parse.log").write_text(
            parser.stdout + parser.stderr, encoding="utf-8")
        summary["suites"] = [s for s in summary["suites"] if s["id"] != "signed-log-parse"]
        summary["suites"].append({
            "id": "signed-log-parse",
            "status": "PASS" if parser.returncode == 0 else "FAIL",
            "duration_s": 0, "checks": 1, "detail": "strict parser evidence",
            "log": str(run_dir / "logs" / "signed-log-parse.log")})
    else:
        summary["suites"] = [s for s in summary["suites"] if s["id"] != "signed-log-parse"]
        summary["suites"].append({"id": "signed-log-parse", "status": "SKIP",
                                  "duration_s": 0, "checks": 0,
                                  "detail": "no fresh signed log"})
    summary["conversation"] = console_demo(run_dir, summary["suites"])
    summary["log"] = str(log_path) if log_path else None
    write_summary(run_dir, summary)
    report = readiness_report(run_dir, summary, log_path)
    summary["suites"].append(report)
    summary["finished"] = now()
    summary["final"] = {"status": final_status(summary["suites"], summary["readiness"]),
                        "message": "fresh offline evidence"}
    write_summary(run_dir, summary)
    dashboard_ok = render_dashboard(run_dir, summary, log_path)
    summary["artifacts"] = {"dashboard": str(run_dir / "dashboard.html"),
                            "readiness": str(run_dir / "readiness.md"),
                            "summary": str(run_dir / "summary.json")}
    if not dashboard_ok:
        summary["final"]["message"] += "; dashboard generation failed"
    write_summary(run_dir, summary)
    publish(run_dir)
    print(render_human(summary))
    return 0 if summary["final"]["status"] != "FAIL" else 1

def render_human(summary):
    lines = ["", f"Run: {summary['run_dir']}", "",
             "| Suite | Status | Checks | Seconds | Detail |",
             "| --- | --- | --- | --- | --- |"]
    for suite in summary["suites"]:
        lines.append(f"| {suite['id']} | {suite['status']} | "
                     f"{suite.get('checks', 'unknown')} | "
                     f"{suite.get('duration_s', '—')} | {suite.get('detail', '')} |")
    readiness = summary.get("readiness", {})
    lines += ["", f"Static: {readiness.get('static', 'UNKNOWN')}",
              f"Simulation: {readiness.get('simulation', 'UNKNOWN')}",
              f"Regression suite: {readiness.get('regression', 'UNKNOWN')}",
              "Live deployment: BLOCKED", "",
              f"Final: {summary['final']['status']} ({summary['final']['message']})",
              f"Dashboard: {summary['artifacts'].get('dashboard', 'unavailable')}",
              f"Report: {summary['artifacts'].get('readiness', 'unavailable')}"]
    return "\n".join(lines)

def report_only():
    if not LATEST.exists():
        print("No previous run. Run --quick or --full first.", file=sys.stderr)
        return 2
    run_dir = pathlib.Path(LATEST.read_text(encoding="utf-8").strip())
    summary_path = run_dir / "summary.json"
    if not summary_path.exists():
        print("The latest run has no summary.", file=sys.stderr)
        return 2
    summary = json.loads(summary_path.read_text(encoding="utf-8"))
    log_path = pathlib.Path(summary["log"]) if summary.get("log") else None
    summary["suites"] = [s for s in summary["suites"] if s["id"] != "readiness-report"]
    write_summary(run_dir, summary)
    summary["suites"].append(readiness_report(run_dir, summary, log_path))
    summary["finished"] = now()
    summary["final"] = {"status": final_status(summary["suites"], summary["readiness"]),
                        "message": "regenerated from existing evidence"}
    write_summary(run_dir, summary)
    render_dashboard(run_dir, summary, log_path)
    summary["artifacts"] = {"dashboard": str(run_dir / "dashboard.html"),
                            "readiness": str(run_dir / "readiness.md"),
                            "summary": str(run_dir / "summary.json")}
    write_summary(run_dir, summary)
    publish(run_dir)
    print(render_human(summary))
    return 0

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    for mode in MODES:
        group.add_argument(f"--{mode}", action="store_true")
    group.add_argument("--report-only", action="store_true")
    args = parser.parse_args(argv)
    if args.report_only:
        return report_only()
    mode = next((name for name in MODES if getattr(args, name.replace("-", "_"))), "full")
    try:
        return execute(mode)
    except KeyboardInterrupt:
        print("Interrupted. Partial evidence stays in the run directory.", file=sys.stderr)
        return 130

if __name__ == "__main__":
    sys.exit(main())
