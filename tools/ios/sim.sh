#!/bin/sh
# iPad simulator helper for the iOS workflow (docs/ipad/PLAN.md P0.2; docs/DEVELOPMENT.md 3.96). macOS only.
#
#   sim.sh boot                        create (once) and boot an iPad on the newest iOS runtime, print its UDID
#   sim.sh spawn <binary> [args...]    run a command-line program inside the booted simulator
#   sim.sh install <app bundle>        install a .app
#   sim.sh launch <bundle id> [args]   start it with its console attached (blocks until it exits)
#   sim.sh screenshot <out.png>
#   sim.sh delete                      shut the simulator down and delete it
set -eu

STATE=${ST_SIM_STATE:-build/ios-sim}
NAME=${ST_SIM_NAME:-st-ipad}
UDID_FILE="$STATE/udid"

die() { echo "sim.sh: $*" >&2; exit 1; }

udid() {
    [ -s "$UDID_FILE" ] || die "no simulator yet: run 'sim.sh boot' first"
    cat "$UDID_FILE"
}

# "<runtime id> <device type id>": the newest available iOS runtime and, from the iPads it supports, a 13-inch iPad Pro
# (else any iPad). ST_SIM_DEVICE names a device type to use instead ("iPad mini (A17 Pro)").
pick() {
    xcrun simctl list runtimes available --json | ST_SIM_DEVICE="${ST_SIM_DEVICE:-}" python3 -c '
import json, os, sys

runtimes = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform", "iOS") == "iOS" and "iOS" in r["name"]]
if not runtimes:
    sys.exit("sim.sh: no iOS simulator runtime installed")
runtime = max(runtimes, key=lambda r: [int(p) for p in r["version"].split(".")])
ipads = [d for d in runtime.get("supportedDeviceTypes", []) if d["name"].startswith("iPad")]
wanted = os.environ["ST_SIM_DEVICE"]
if wanted:
    choice = [d for d in ipads if d["name"] == wanted]
else:
    choice = [d for d in ipads if d["name"].startswith("iPad Pro 13-inch")] or ipads
if not choice:
    sys.exit("sim.sh: no matching iPad for %s: %s" % (runtime["name"], ", ".join(d["name"] for d in ipads)))
print(runtime["identifier"], choice[-1]["identifier"])
'
}

cmd=${1:-}
[ -n "$cmd" ] || die "usage: sim.sh boot|spawn|install|launch|screenshot|delete"
shift

case "$cmd" in
boot)
    mkdir -p "$STATE"
    if [ ! -s "$UDID_FILE" ]; then
        picked=$(pick)
        runtime=${picked% *}
        device=${picked#* }
        echo "sim.sh: creating $NAME ($device, $runtime)" >&2
        xcrun simctl create "$NAME" "$device" "$runtime" >"$UDID_FILE"
    fi
    id=$(udid)
    # -b boots it if needed and waits until it is up.
    xcrun simctl bootstatus "$id" -b >&2
    echo "$id"
    ;;
spawn)
    [ $# -ge 1 ] || die "spawn needs a binary"
    id=$(udid)
    xcrun simctl spawn "$id" "$@"
    ;;
install)
    [ $# -eq 1 ] || die "install needs an app bundle"
    xcrun simctl install "$(udid)" "$1"
    ;;
launch)
    [ $# -ge 1 ] || die "launch needs a bundle id"
    id=$(udid)
    xcrun simctl launch --console-pty "$id" "$@"
    ;;
screenshot)
    [ $# -eq 1 ] || die "screenshot needs an output file"
    mkdir -p "$(dirname "$1")"
    xcrun simctl io "$(udid)" screenshot --type=png "$1"
    ;;
delete)
    if [ -s "$UDID_FILE" ]; then
        xcrun simctl shutdown "$(udid)" >/dev/null 2>&1 || true
        xcrun simctl delete "$(udid)"
        rm -f "$UDID_FILE"
    fi
    ;;
*)
    die "unknown command '$cmd'"
    ;;
esac
