#!/bin/sh
# Generate and lint the reviewed UID 502 LaunchAgent property list for the
# permanent AEGIS Conversation Service. This script never copies a plist into
# ~/Library/LaunchAgents and never calls launchctl. The operator performs
# installation and startup only after separate approval.
set -eu

q=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
root=$(CDPATH= cd -- "$q/../../../.." && pwd)
mode=output
target="$root/.build/phase52-launch-agent"
case "${1:-}" in
    "") ;;
    --stdout) mode=stdout ;;
    --output)
        [ "$#" = 2 ] && [ -n "$2" ] || {
            printf '%s\n' 'Usage: service-launch-agent.sh [--stdout | --output DIR]' >&2
            exit 2
        }
        target=$2
        ;;
    *)
        printf '%s\n' 'Usage: service-launch-agent.sh [--stdout | --output DIR]' >&2
        exit 2
        ;;
esac

if [ "$mode" = output ]; then
    /bin/mkdir -p "$target"
fi

plist=$(/usr/bin/python3 - "$mode" "$target" <<'PY'
import pathlib
import plistlib
import sys

mode, target = sys.argv[1], sys.argv[2]
home = "/Users/AEGISaegis"
label = "com.aegis.conversation.service"
executable = home + "/Applications/AEGIS Conversation Service.app/Contents/MacOS/AEGISMessaging"
log = home + "/Library/Logs/AEGIS Conversation Service.log"
job = {
    "Label": label,
    "ProgramArguments": [executable, "--service"],
    "RunAtLoad": False,
    # SuccessfulExit implies RunAtLoad in launchd.plist(5). AfterInitialDemand
    # defers keep-alive checks until an explicit demand (launchctl kickstart).
    "KeepAlive": {"SuccessfulExit": False, "AfterInitialDemand": True},
    "ThrottleInterval": 10,
    "ExitTimeOut": 10,
    "ProcessType": "Background",
    "LimitLoadToSessionType": "Aqua",
    "AbandonProcessGroup": False,
    "Umask": 0o077,
    "WorkingDirectory": home,
    "StandardOutPath": log,
    "StandardErrorPath": log,
    "EnvironmentVariables": {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
}
# Refuse to write a configuration that could enable a capability or start at
# login without review.
assert job["Label"] == label
assert job["ProgramArguments"] == [executable, "--service"]
assert job["RunAtLoad"] is False
assert job["KeepAlive"] == {"SuccessfulExit": False, "AfterInitialDemand": True}
assert job["ThrottleInterval"] >= 10
assert set(job["EnvironmentVariables"]) == {"PATH"}
data = plistlib.dumps(job, fmt=plistlib.FMT_XML, sort_keys=True)
if mode == "stdout":
    sys.stdout.write(data.decode())
else:
    path = pathlib.Path(target) / (label + ".plist")
    path.write_bytes(data)
    path.chmod(0o644)
    print(path)
PY
)

if [ "$mode" = stdout ]; then
    printf '%s' "$plist"
    exit 0
fi

/usr/bin/plutil -lint "$plist" >/dev/null
/usr/libexec/PlistBuddy -c 'Print :Label' "$plist" | /usr/bin/grep -Fx 'com.aegis.conversation.service' >/dev/null
/usr/libexec/PlistBuddy -c 'Print :RunAtLoad' "$plist" | /usr/bin/grep -Fx 'false' >/dev/null
/usr/libexec/PlistBuddy -c 'Print :KeepAlive:SuccessfulExit' "$plist" | /usr/bin/grep -Fx 'false' >/dev/null
/usr/libexec/PlistBuddy -c 'Print :KeepAlive:AfterInitialDemand' "$plist" | /usr/bin/grep -Fx 'true' >/dev/null
printf 'LAUNCH_AGENT_PLIST=%s\n' "$plist"
printf 'LAUNCH_AGENT_LABEL=com.aegis.conversation.service\n'
printf 'LAUNCH_AGENT_LINT=PASS\n'
printf 'LAUNCH_AGENT_INSTALLED=NO\n'
