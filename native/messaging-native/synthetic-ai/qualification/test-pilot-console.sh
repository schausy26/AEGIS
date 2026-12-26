#!/bin/sh
# Offline regression tests for the developer console. No model or Messages.
set -eu
q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
root=$(CDPATH= cd -- "$q/../../../.." && pwd)
dir=$(/usr/bin/mktemp -d "$root/.build/pilot-console-tests.XXXXXXXX")
case "$dir" in "$root/.build/pilot-console-tests."*) ;; *) echo "Unexpected test directory" >&2; exit 1;; esac
trap 'rm -rf "$dir"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
run() { sh "$q/pilot-console.sh" --script "$1"; }
check() { printf '%s\n' "$1" | /usr/bin/grep -Eq "$2" || fail "$3 (missing: $2)"; }

# Base session: PING, recall, reset, replay, state, timings.
cat > "$dir/base.txt" <<'EOF'
PING
ASK Remember fixture phrase cobalt
ASK Recall the fixture phrase.
PING
STATE
RESET
ASK Recall the fixture phrase.
ASK Replay probe
REPLAY
STATE
QUIT
EOF
base=$(run "$dir/base.txt")
check "$base" 'SIMULATION ONLY' 'simulation banner'
check "$base" 'SIMULATED REPLY: AEGIS ONLINE' 'PING reply'
check "$base" 'SIMULATED REPLY: cobalt' 'recall'
check "$base" 'SIMULATED CONTEXT CLEARED' 'reset'
check "$base" 'SIMULATED REPLY: No fixture phrase.' 'post-reset recall'
check "$base" 'REPLAY REFUSED: the protected ledger already consumed this identifier.' 'replay refusal'
check "$base" '^simulated stage=command command=ASK result=askSimulated context=[0-9]+ timings_us simulation=[0-9]+ total=[0-9]+$' 'ASK timing record'
check "$base" 'simulator stage=stop result=PASS' 'clean stop'
[ "$(printf '%s\n' "$base" | /usr/bin/grep -c '^SIMULATED REPLY:')" = 6 ] || fail "expected six replies"
[ "$(printf '%s\n' "$base" | /usr/bin/grep -c '^simulated stage=command command=PING result=pingSimulated context=0 timings_us simulation=0')" = 2 ] || fail "PING timing reset"
if printf '%s' "$base" | /usr/bin/grep -q "$(printf '\033')"; then fail "ANSI leaked into redirected output"; fi

# Five, six and seven short ASKs must retain exactly four committed exchanges.
for count in 5 6 7; do
    file="$dir/asks-$count.txt"
    : > "$file"
    for word in one two three four five six seven; do
        index=$(printf '%s\n' one two three four five six seven | /usr/bin/grep -n "^$word$" | /usr/bin/cut -d: -f1)
        if [ "$index" -le "$count" ]; then printf 'ASK %s\n' "$word" >> "$file"; fi
    done
    printf 'HISTORY\nQUIT\n' >> "$file"
    output=$(run "$file")
    check "$output" 'Committed conversation .* 4 exchange' "$count ASKs retain four exchanges"
    case "$count" in
        5) check "$output" '1. user: two' 'five asks start at two';;
        6) check "$output" '1. user: three' 'six asks start at three';;
        7) check "$output" '1. user: four' 'seven asks start at four';;
    esac
    if printf '%s\n' "$output" | /usr/bin/grep -q 'user: one$'; then fail "evicted exchange displayed"; fi
done

# Byte budget evicts the older exchange before the exchange cap.
long=$(/usr/bin/python3 -c 'print("a"*400)')
short=$(/usr/bin/python3 -c 'print("b"*200)')
printf 'ASK %s\nASK %s\nHISTORY\nQUIT\n' "$long" "$short" > "$dir/evict.txt"
evicted=$(run "$dir/evict.txt")
check "$evicted" 'Committed conversation .* 1 exchange' 'byte-budget eviction'
check "$evicted" 'user: bbb' 'newest exchange retained'

# All reset aliases clear state, repeat safely and leave the console usable.
cat > "$dir/reset.txt" <<'EOF'
ASK Remember fixture phrase Aurora
ASK Recall the fixture phrase.
ASK RESET
HISTORY
AEGIS ASK RESET
HISTORY
RESET
RESET
HISTORY
ASK Recall the fixture phrase.
ASK hello
QUIT
EOF
reset=$(run "$dir/reset.txt")
check "$reset" 'SIMULATED REPLY: Aurora' 'recall before reset'
[ "$(printf '%s\n' "$reset" | /usr/bin/grep -c '^No committed exchanges.$')" = 3 ] || fail "reset aliases did not clear history"
check "$reset" 'SIMULATED REPLY: No fixture phrase.' 'recall after reset'
check "$reset" 'SIMULATED REPLY: Synthetic reply.' 'console usable after reset'
if printf '%s\n' "$reset" | /usr/bin/grep -q '^REFUSED'; then fail "reset reported a refusal"; fi

# Crimson typed lookup through the real ASK entry point. The selected
# provider is 'fixed' so an uncrouted request would return 'Synthetic reply.'
cat > "$dir/crimson.txt" <<'EOF'
PROVIDER fixed
ASK CRIMSON 2026-12-08
ASK CRIMSON 2026-12-08 teacher=Grace title=Math Help
ASK CRIMSON 2026-12-08 title=mAtH hElP
ASK CRIMSON 2026-12-08 teacher=Grace
ASK CRIMSON 2026-12-08 teacher=Grace page=2
ASK CRIMSON 2026-12-08 teacher=Grace page=2
ASK CRIMSON 2026-12-09
ASK CRIMSON 2026-12-11
ASK CRIMSON 2026-12-15
ASK CRIMSON 2026-12-10
ASK CRIMSON 2026-12-08 teacher=Nobody
ASK CRIMSON 2026-12-08 teacher=Grace title=Math Help page=3
ASK CRIMSON
ASK CRIMSON 2026-13-40
ASK CRIMSON 2026-12-08 teacher=
ASK CRIMSON 2026-12-08 room=F12
ASK CRIMSON 2026-12-08 teacher=Grace teacher=Lee
ASK CRIMSON 2026-12-08 ENROLL
ASK CRIMSON 2026-12-08 CONFIRM abc
ASK CRIMSON 2026-12-08 page=0
ASK CRIMSON 2026-12-08 teacher=Grace title=Math Help
REPLAY
QUIT
EOF
crimson=$(run "$dir/crimson.txt")
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 1/6: Math Help with Grace Example, room F12, 7 open spots, 2026-12-08 \(next page=2\)' 'crimson first page row'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 1/1: Math Help with Grace Example, room F12, 7 open spots, 2026-12-08' 'crimson combined multiword filter'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 1/2: Math Help with Grace Example, .* \(next page=2\)' 'crimson mixed case filter'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 2/2: Quiet Study with Grace Example, room unknown, open, count unknown, 2026-12-08' 'crimson page two and unknown room and count'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 1/2: Science Lab with Aurora Example, 2 open spots, 2026-12-09 \(next page=2\)' 'crimson second date'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 2026-12-11: no sessions listed \(confirmed empty date\)' 'crimson confirmed empty date'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 2026-12-15: date not displayed \(source 2026-12-08\)' 'crimson date not displayed'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 1/1: 超長いタイトル🎓 Math Help Session With …, Grace Example, 2026-12-10' 'crimson oversized unicode row fails safe'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON 2026-12-08: no matching sessions' 'crimson no match'
check "$crimson" 'SIMULATED REPLY: sim CRIMSON page 3/1 out of range' 'crimson page out of range'
check "$crimson" 'REPLAY REFUSED: the protected ledger already consumed this identifier.' 'crimson replay refused'
[ "$(printf '%s\n' "$crimson" | /usr/bin/grep -c '^SIMULATED REPLY:')" = 13 ] || fail "expected 13 crimson replies"
[ "$(printf '%s\n' "$crimson" | /usr/bin/grep -c '^REFUSED: no simulated reply. Result: mockFailed.$')" = 8 ] || fail "expected 8 local crimson refusals"
[ "$(printf '%s\n' "$crimson" | /usr/bin/grep -c 'SIMULATED REPLY: sim CRIMSON 2/2: Quiet Study')" = 2 ] || fail "crimson pagination was not stable"
if printf '%s\n' "$crimson" | /usr/bin/grep -q 'Synthetic reply.'; then fail "crimson query fell back to the generic provider"; fi
printf '%s\n' "$crimson" | /usr/bin/python3 -c 'import sys
prefix = "SIMULATED REPLY: "
lines = [line.rstrip("\n")[len(prefix):] for line in sys.stdin if line.startswith(prefix)]
sys.exit(0 if lines and all(len(line.encode("utf-8")) <= 96 for line in lines) else 1)' || fail "crimson reply exceeded 96 UTF-8 bytes"

# Natural-language Crimson turns through the existing ASK entry point.
cat > "$dir/crimson-nl.txt" <<'EOF'
PROVIDER fixed
ASK Who has crimson hour tomorrow?
ASK The second one.
ASK Does Ford have any spots left today?
ASK Show me Rider's crimson sessions.
ASK Find me a quiet study hall.
ASK The second one.
ASK What about Thursday?
ASK Never mind.
ASK The second one.
ASK Sign me up for Ford crimson hour.
ASK hello
QUIT
EOF
crimson_nl=$(run "$dir/crimson-nl.txt")
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON 1/2: Science Lab with Aurora Example, 2 open spots, 2026-12-09 \(next page=2\)' 'natural-language tomorrow lookup'
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON 2/2: Math Help with Grace Example, room F12, 4 open spots, 2026-12-09' 'natural-language ordinal follow-up'
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON 1/1: Robotics Lab with Ford Example, room A1, 3 open spots, 2026-12-08' 'natural-language teacher availability'
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON 1/1: Math Help with Rider Example, room unknown, full, 2026-12-08' 'natural-language possessive teacher'
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON: 2 matches; reply with an ordinal or never mind' 'natural-language ambiguous title asks clarification'
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON 2/2: Study Hall with Lee Example, room unknown, unknown, 2026-12-08' 'natural-language title choice'
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON 2026-12-10: no matching sessions' 'natural-language date follow-up'
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON: cancelled. Nothing was changed.' 'natural-language cancellation'
check "$crimson_nl" 'SIMULATED REPLY: sim CRIMSON preview \(not enrolled\): 2026-12-08, Robotics Lab with Ford Example, room A1, 3 open' 'natural-language enrollment preview only'
[ "$(printf '%s\n' "$crimson_nl" | /usr/bin/grep -c '^SIMULATED REPLY: Synthetic reply.$')" -ge 2 ] || fail "non-Crimson turns did not fall back normally"
[ "$(printf '%s\n' "$crimson_nl" | /usr/bin/grep -c '^SIMULATED REPLY:')" -eq 11 ] || fail "expected 11 natural-language replies"
if printf '%s\n' "$crimson_nl" | /usr/bin/grep -Eqi 'enrolled successfully|signed up|success'; then fail "enrollment claim leaked"; fi

# Developer commands, fictional capabilities and scenario reporting.
cat > "$dir/dev.txt" <<'EOF'
STATUS
LIMITS
METRICS
DIAGNOSTICS
SESSION
CHECK
VERSION
PROVIDERS
PROVIDER timeout
ASK timeout probe
PROVIDER fixture
CAPABILITIES
CAPABILITY calendar.lookup
SIMULATE calendar.lookup
CAPABILITY school.crimson.lookup
SIMULATE school.crimson.lookup
SIMULATE reminders.create
SIMULATE weather.lookup
SCENARIOS
SCENARIO 19
SCENARIO 13
SCENARIO 22
SCENARIO 24
CLEAR
QUIT
EOF
dev=$(run "$dir/dev.txt")
check "$dev" 'Mode: Offline simulation' 'status mode'
check "$dev" 'Provider: fixture' 'provider selection'
check "$dev" 'CHECK: PASS' 'self check'
check "$dev" 'Checkpoint: ' 'version'
check "$dev" 'SIMULATED CAPABILITY — calendar.lookup' 'capability simulation'
check "$dev" 'Authorization: Calendar access' 'capability description'
check "$dev" 'No reminder was created.' 'reminder simulation is explicit'
check "$dev" 'Name: Crimson Hour lookup' 'crimson capability described'
check "$dev" 'Effect: read-only' 'crimson capability is read-only'
check "$dev" 'sim CRIMSON 1/1: Math Help with Grace Example, room F12, 7 open spots, 2026-12-08' 'crimson capability simulation runs lookup'
check "$dev" 'NOT RUN: scenario 13 is covered by the signed-suite.' 'timeout scenario names the signed suite'
check "$dev" 'NOT RUN: scenario 22 is covered by the route-suite.' 'late-response scenario names the route suite'
check "$dev" 'NOT RUN: scenario 24 is covered by the parser-suite.' 'external scenario is not marked passed'
check "$dev" 'CLEAR skipped' 'clear respects redirection'
check "$dev" 'command=ASK result=mockFailed' 'timeout provider category'

# Every console scenario executes its own assertions and passes.
: > "$dir/scenarios.txt"
for id in 01 02 03 04 05 06 07 08 09 11 12 19 20 21 23 28 30 31 32 33 34; do
    printf 'SCENARIO %s\n' "$id" >> "$dir/scenarios.txt"
done
printf 'QUIT\n' >> "$dir/scenarios.txt"
scenarios=$(run "$dir/scenarios.txt")
[ "$(printf '%s\n' "$scenarios" | /usr/bin/grep -c '^PASS$')" = 21 ] || fail "not all 21 console scenarios passed"
if printf '%s\n' "$scenarios" | /usr/bin/grep -q '^FAIL$'; then fail "a console scenario failed"; fi
check "$scenarios" 'Cleanup: temporary ledger removed' 'scenario cleanup'

echo "checks=18"
echo "PASS console conversation window, reset aliases, eviction, commands, capabilities, crimson lookup and 21 scenarios"
