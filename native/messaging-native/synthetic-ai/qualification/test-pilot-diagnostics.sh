#!/bin/sh
# Offline only. Compile the pilot against dummy paths and reject a local socket pair.
set -eu
umask 077
q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
s=$(dirname "$q")
root=$(CDPATH= cd -- "$s/../../.." && pwd)
mkdir -p "$root/.build"
b=$(mktemp -d "$root/.build/diagnostics.XXXXXXXX")
export CLANG_MODULE_CACHE_PATH="$root/.build/modules"
/usr/bin/python3 "$q/export_sources.py" "$root" "$b"
cd "$b"
cat > Config.swift <<'SWIFT'
enum GuardianPin {
    static let path = "/dev/null/guardian"
    static let hash = ""
}
enum FixtureConfig {
    static let stage = "/dev/null"
    static let socket = stage + "/ipc.sock"
    static let activation = stage + "/activate.sock"
    static let serverUID: UInt32 = 501
    static let clientUID: UInt32 = 0 // Always rejected by authenticate.
    static let crossAccount = true
    static let serverPin = ""
    static let control = ""
}
SWIFT
sed '/^@main$/d' "$q/PilotBackend.swift" > DiagnosticTest.swift
cat >> DiagnosticTest.swift <<'SWIFT'

@main
struct Test {
    static func main() throws {
        var pair = [Int32](repeating: -1, count: 2)
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[0]); close(pair[1]) }
        let diagnostic = PilotDiagnostic()
        do {
            try PilotBackend.serve(pair[0], clientPin: "", diagnostic: diagnostic)
            fatalError("Unexpected admission")
        } catch {
            precondition(diagnostic.refusal(error) == "phase25 stage=request result=REFUSED step=authenticate reason=peer")
        }
        let fresh = PilotDiagnostic()
        precondition(fresh.step == .configure)
        fresh.step = .tokenize
        precondition(fresh.refusal(TransportError.timeout).hasSuffix("step=tokenize reason=timeout"))
        let secret = NSError(domain: "private", code: 7, userInfo: [NSLocalizedDescriptionKey: "private prompt"])
        precondition(fresh.refusal(secret) == "phase25 stage=request result=REFUSED step=tokenize reason=other")
        precondition(fresh.refusal(InferenceError.recoveryRequired).hasSuffix("reason=recovery_required"))
        func total(_ record: String) -> Int {
            Int(record.split(separator: " ").first { $0.hasPrefix("total=") }!.dropFirst(6))!
        }
        func value(_ record: String, _ name: String) -> Int? {
            record.split(separator: " ").first { $0.hasPrefix(name + "=") }
                .flatMap { Int($0.dropFirst(name.count + 1)) }
        }
        // A mutable counter replaces wall-clock sleeps, so each phase value is exact.
        var tick: UInt64 = 1_000_000_000
        let timed = PilotDiagnostic(now: { tick })
        tick += 20_000_000
        timed.step = .authenticate
        tick += 30_000_000
        let line = timed.timings()
        precondition(line.hasPrefix("phase25 stage=request timings_ms auth="))
        precondition(line.contains(" total="))
        let fields = line.split(separator: " ").dropFirst(3)
        precondition(fields.allSatisfy { field in
            let pair = field.split(separator: "=", omittingEmptySubsequences: false)
            return pair.count == 2 && !pair[0].isEmpty && pair[1].allSatisfy { $0.isNumber }
        })
        precondition(total(line) == 50)
        tick += 10_000_000
        precondition(total(timed.timings()) == 60)
        let failed = fresh.timings()
        precondition(failed.contains(" tokenize=") && !failed.contains(" write=") && total(failed) >= 0)
        tick = 1_000_000_000
        let attributed = PilotDiagnostic(now: { tick })
        attributed.step = .tokenize
        tick += 20_000_000
        attributed.beginCleanup(TransportError.invalidFrame)
        tick += 60_000_000
        precondition(attributed.refusal(TransportError.invalidFrame).hasSuffix("step=tokenize reason=frame"))
        let failureLine = attributed.timings()
        precondition(value(failureLine, "tokenize") == 20 && value(failureLine, "cleanup") == 60)
        precondition(total(failureLine) == 80)
        precondition(value(failureLine, "encode") == nil && value(failureLine, "write") == nil)
        tick = 1_000_000_000
        let redacted = PilotDiagnostic(now: { tick })
        redacted.step = .tokenize
        redacted.beginCleanup(secret)
        redacted.cleanupFailed(secret)
        precondition(redacted.refusal(secret) ==
            "phase25 stage=request result=REFUSED step=tokenize reason=other cleanup_reason=other")
        let dual = PilotDiagnostic(now: { tick })
        dual.step = .tokenize
        tick += 20_000_000
        dual.beginCleanup(TransportError.invalidFrame)
        tick += 60_000_000
        dual.cleanupFailed(InferenceError.processFailed)
        precondition(dual.refusal(TransportError.invalidFrame) ==
            "phase25 stage=request result=REFUSED step=tokenize reason=frame cleanup_reason=process")
        precondition(!dual.retires(after: TransportError.invalidFrame))
        tick = 1_000_000_000
        let retiring = PilotDiagnostic(now: { tick })
        retiring.step = .modelStartup
        tick += 40_000_000
        retiring.beginCleanup(TransportError.timeout)
        tick += 25_000_000
        retiring.cleanupFailed(InferenceError.recoveryRequired)
        precondition(retiring.refusal(InferenceError.recoveryRequired) ==
            "phase25 stage=request result=REFUSED step=modelStartup reason=timeout cleanup_reason=recovery_required")
        precondition(retiring.retires(after: InferenceError.recoveryRequired))
        precondition(retiring.retires(after: TransportError.timeout))
        precondition(value(retiring.timings(), "ready") == 40 && value(retiring.timings(), "cleanup") == 25)
        tick = 1_000_000_000
        let late = PilotDiagnostic(now: { tick })
        late.step = .validateAnswer
        late.beginCleanup(nil)
        tick += 30_000_000
        late.cleanupFailed(InferenceError.recoveryRequired)
        precondition(late.refusal(InferenceError.recoveryRequired) ==
            "phase25 stage=request result=REFUSED step=cleanup reason=recovery_required")
        precondition(late.retires(after: InferenceError.recoveryRequired))
        tick = 1_000_000_000
        let normal = PilotDiagnostic(now: { tick })
        normal.step = .validateAnswer
        normal.beginCleanup(nil)
        tick += 10_000_000
        precondition(normal.failureStep == nil && value(normal.timings(), "cleanup") == 10)
        print("PASS peer refusal, fresh state, timeout, redaction, recovery and numeric timings")
        print("PASS deterministic failure-path cleanup attribution with the original failure step")
        print("PASS dual failure keeps both categories and recovery still retires")
    }
}
SWIFT
/usr/bin/xcrun clang -c "$q/ModelSample.c" -o ModelSample.o
/usr/bin/xcrun swiftc -swift-version 5 -D AEGIS_QUALIFICATION_REAL -D AEGIS_EXPERIMENTAL_CHAT \
    -D AEGIS_CONVERSATION_PILOT Config.swift DiagnosticTest.swift AuthenticatedTransport.swift \
    PeerIdentity.swift RequestCorrelation.swift ChatProtocol.swift "$q/QualificationMetrics.swift" \
    "$q/RunnerQualification.swift" OwnedChild.swift VerifiedPeerProcess.swift VerifiedLocalInference.swift \
    RuntimeAdmission.swift ConversationMemory.swift LocalInference.swift ReviewJobActivation.swift \
    "$s/SyntheticConversationContext.swift" "$s/ipc/FixtureWire.swift" "$s/ipc/ContextWire.swift" \
    ModelSample.o -framework Security -lsqlite3 -lbsm -o diagnostics
./diagnostics

# Exercise the actual documented filters on synthetic input only.
# Never execute the runbook or open the staged log.
/usr/bin/python3 -B - "$q/PHASE_2_5.md" <<'PY'
from pathlib import Path
import shlex
import subprocess
import sys

patterns = [shlex.split(line)[2] for line in Path(sys.argv[1]).read_text().splitlines()
            if line.startswith("/usr/bin/grep -E '^phase25 stage=request ")]
assert len(patterns) == 2
prefix = "phase25 stage=request "
refused = prefix + "result=REFUSED step=tokenize reason=frame"
timed = prefix + "timings_ms auth=1 tokenize=2 cleanup=3 total=6"
valid = [prefix + "result=CLEANUP_AND_RESPONSE_PASS", refused,
         refused + " cleanup_reason=process", refused + " cleanup_reason=recovery_required"]
invalid = [refused + " cleanup_reason=private", refused + " extra=private",
           refused + " cleanup_reason=process cleanup_reason=process",
           timed + " extra=1", timed.replace("auth", "private"), timed.replace("=1", "=private")]
for pattern, expected in zip(patterns, [valid, [timed]]):
    filtered = subprocess.check_output(["/usr/bin/grep", "-E", pattern], text=True,
                                       input="\n".join(valid + [timed] + invalid) + "\n")
    assert filtered.splitlines() == expected
print("PASS documented filters accept ordinary and dual failures and reject unknown fields")
PY
