#!/bin/bash
# P9.2 (docs/ipad/PLAN.md): the app at every iPad size we care about, one launch per size, a screenshot per page.
#
#   size-matrix.sh <Electra executable> <screens dir> <logs dir>
#
# Portrait sizes run in a box of that size (--window-size) on the booted 13" simulator; landscape ones turn it first
# (--orientation landscape). The 13" sizes use the whole screen. Each launch plays SHADETUBE_TOUCH_DEMO: Home, search
# results, the first artist card, Library, Settings, Radio, the queue panel, Now Playing; then --screenshot ends it.
# Needs a seeded profile ($SEED, YouTube Music catalog) like the other app steps. Exit status: 1 when a launch failed or a
# screenshot is missing.
set -u
EXE=$1
SHOTS=$2
LOGS=$3
mkdir -p "$SHOTS" "$LOGS"
SEED_ROOT=${RUNNER_TEMP:-/tmp}/electra-sizes
fail=0

run_size() {   # <name> <orientation> [<WxH>]
    local name=$1 orient=$2 size=${3:-}
    local seed="$SEED_ROOT/$name"
    rm -rf "$seed"; mkdir -p "$seed"
    printf '{"openCatalog":"ytmusic"}' > "$seed/settings.json"
    local d="$SHOTS/$name"
    mkdir -p "$d"
    local demo="14000:shot $d/1-home.png"
    demo="$demo;100:route search:Rick Astley;9000:shot $d/2-search.png"
    demo="$demo;100:tapw MediaCard;7000:shot $d/3-artist.png"
    demo="$demo;100:route library;4000:shot $d/4-library.png"
    demo="$demo;100:route settings;3000:shot $d/5-settings.png"
    demo="$demo;100:route radio;6000:shot $d/6-radio.png"
    demo="$demo;100:route queue;2500:shot $d/7-queue.png;100:route queue-off"
    demo="$demo;100:route nowplaying;3000:shot $d/8-nowplaying.png"
    local args=(--preview --route home --play "Rick Astley - Never Gonna Give You Up" --orientation "$orient")
    [ -n "$size" ] && args+=(--window-size "$size")
    echo "== $name ($orient${size:+, $size})"
    SIMCTL_CHILD_SHADETUBE_DATA_DIR="$seed" SIMCTL_CHILD_SHADETUBE_TOUCH_DEMO="$demo" \
        tools/ios/run-app.sh "$EXE" "${args[@]}" --screenshot 56000 "$d/9-end.png" >"$LOGS/size-$name.txt" 2>&1 || {
        echo "   launch failed (see size-$name.txt)"; fail=1; }
    grep -E 'touch demo: (shot|tap|route)|dev:|resized' "$LOGS/size-$name.txt" | head -20
    for f in 1-home 2-search 3-artist 4-library 5-settings 6-radio 7-queue 8-nowplaying; do
        [ -s "$d/$f.png" ] || { echo "   missing $f.png"; fail=1; }
    done
}

run_size mini-portrait portrait 744x1133
run_size air11-portrait portrait 820x1180
run_size pro13-portrait portrait
run_size mini-landscape landscape 1133x744
run_size air11-landscape landscape 1180x820
run_size pro13-landscape landscape
exit $fail
