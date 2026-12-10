#!/bin/sh
# Runs a test app in the booted iPad simulator (docs/ipad/PLAN.md P3; docs/DEVELOPMENT.md 3.96). macOS only.
#
#   run-app.sh <executable> [args...]
#
# The executable (built for the simulator, a UIApplicationMain program) is wrapped into an ad-hoc signed Electra.app
# (packaging/ios/make-ipa.sh), installed with tools/ios/sim.sh and launched with its console attached: what the app
# prints reaches this script's stdout. Fails when the launch fails or the app printed a line containing "FAILED"
# (simctl does not reliably pass the app's exit status on, so the output counts too). Needs `sim.sh boot` first.
# ST_SIM_PRIVACY="grant microphone; revoke photos": simctl privacy actions for the app, run after the install.
set -eu
# The launch's own status, not tee's (macOS's /bin/sh is bash).
set -o pipefail

die() { echo "run-app.sh: $*" >&2; exit 1; }

[ $# -ge 1 ] || die "usage: run-app.sh <executable> [args...]"
EXE=$1
shift
[ -f "$EXE" ] || die "no executable $EXE"

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
cd "$ROOT"   # sim.sh keeps its state relative to the repository

WORK=${ST_APP_WORK:-build/ios-run-app}
rm -rf "$WORK"
mkdir -p "$WORK"
ST_ADHOC=1 "$ROOT/packaging/ios/make-ipa.sh" "$EXE" "$WORK/app.ipa" 0.0.0 1 >&2
unzip -q "$WORK/app.ipa" -d "$WORK/unpacked"
APP="$WORK/unpacked/Payload/Electra.app"
BUNDLE_ID=${ST_BUNDLE_ID:-az.electra.ipad}

UDID=$("$HERE/sim.sh" boot)
xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
"$HERE/sim.sh" install "$APP"
if [ -n "${ST_SIM_PRIVACY:-}" ]; then
    echo "$ST_SIM_PRIVACY" | tr ';' '\n' | while read -r action service; do
        [ -n "$action" ] || continue
        xcrun simctl privacy "$UDID" "$action" "$service" "$BUNDLE_ID" >&2 || die "simctl privacy $action $service failed"
        echo "run-app.sh: privacy $action $service" >&2
    done
fi

OUT="$WORK/console.txt"
status=0
# --console (not --console-pty): CI has no terminal. stdout and stderr of the app come out here.
xcrun simctl launch --console "$UDID" "$BUNDLE_ID" "$@" 2>&1 | tee "$OUT" || status=$?
[ "$status" -eq 0 ] || die "launch failed or the app exited with status $status"
if grep -q "FAILED" "$OUT"; then die "the app reported a failure"; fi
