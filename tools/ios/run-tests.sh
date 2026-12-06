#!/bin/sh
# Runs the test programs of tests/CMakeLists.txt (_ios_tests) inside the booted iPad simulator (docs/ipad/PLAN.md P3;
# docs/DEVELOPMENT.md 3.96). macOS; `tools/ios/sim.sh boot` first. The programs are built by build-ios.sh for
# the iphonesimulator SDK.
#
#   run-tests.sh <build dir> [test folder...]     e.g. run-tests.sh build/ios-iphonesimulator-debug
#
# Each program runs with a fresh SHADETUBE_DATA_DIR and a short TMPDIR (unix socket paths are limited to 104 bytes)
# under /tmp, the null audio backend and its offline arguments, a time limit (ST_TEST_TIMEOUT seconds, default 120)
# and its output in out/logs/tests/<program>.txt (ST_TEST_LOGS moves it). Exit status: 1 if any program failed.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
BUILD=${1:?usage: run-tests.sh <build dir> [test folder...]}
shift
BUILD=$(cd "$BUILD" && pwd)
TIMEOUT=${ST_TEST_TIMEOUT:-120}
LOGS=${ST_TEST_LOGS:-$ROOT/out/logs/tests}
mkdir -p "$LOGS"

if [ $# -gt 0 ]; then
    TESTS="$*"
else
    # The names inside set(_ios_tests ...) (a Windows checkout has CRLF line ends).
    TESTS=$(tr -d '\r' <"$ROOT/tests/CMakeLists.txt" | awk '
        /^[ \t]*set\(_ios_tests/ { on = 1; sub(/.*set\(_ios_tests/, "") }
        on { sub(/#.*/, ""); end = sub(/\).*/, ""); for (i = 1; i <= NF; i++) print $i; if (end) on = 0 }')
fi

ROOT_TMP=$(mktemp -d /tmp/stt.XXXXXX)
trap 'rm -rf "$ROOT_TMP"' EXIT

programs=0
failed=0
for t in $TESTS; do
    exes=$(find "$BUILD/tests/$t" -maxdepth 1 -type f -perm -u+x -name '*_test' 2>/dev/null | sort)
    if [ -z "$exes" ]; then
        echo "FAIL $t: no *_test program in $BUILD/tests/$t"
        failed=$((failed + 1))
        continue
    fi
    for exe in $exes; do
        name=$(basename "$exe")
        programs=$((programs + 1))
        # The arguments that select a program's offline mode (docs/DEVELOPMENT.md 5.2); the others are offline already.
        case "$name" in
        mb_test) args=--offline ;;
        *) args= ;;
        esac
        dir="$ROOT_TMP/$programs"
        mkdir -p "$dir/p" "$dir/t"
        log="$LOGS/$name.txt"
        echo "::group::$t/$name $args"
        # shellcheck disable=SC2086  # $args is empty or one word
        SIMCTL_CHILD_SHADETUBE_DATA_DIR="$dir/p" SIMCTL_CHILD_TMPDIR="$dir/t" SIMCTL_CHILD_SHADETUBE_AUDIO_BACKEND=null \
            SIMCTL_CHILD_SHADETUBE_CA_BUNDLE="$ROOT/assets/ios/cacert.pem" \
            "$ROOT/tools/ios/sim.sh" spawn "$exe" $args >"$log" 2>&1 &
        pid=$!
        waited=0
        timedout=0
        while kill -0 "$pid" 2>/dev/null; do
            if [ "$waited" -ge "$TIMEOUT" ]; then
                timedout=1
                kill "$pid" 2>/dev/null
                pkill -f "$exe" 2>/dev/null   # the simulator's process is a process of the Mac too
                break
            fi
            sleep 1
            waited=$((waited + 1))
        done
        wait "$pid"
        code=$?
        [ "$timedout" -eq 0 ] || code=124
        tail -n 40 "$log"
        echo "::endgroup::"
        rm -rf "$dir"
        if [ "$code" -eq 0 ]; then
            echo "PASS $t/$name"
        else
            echo "FAIL $t/$name (exit $code$([ "$timedout" -eq 0 ] || echo ", timed out after ${TIMEOUT}s"))"
            failed=$((failed + 1))
        fi
    done
done
echo "$(echo "$TESTS" | wc -w | tr -d ' ') test folders, $programs programs run, $failed failed"
[ "$failed" -eq 0 ]
