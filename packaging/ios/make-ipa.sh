#!/bin/sh
# Packs a built iPad executable into an unsigned .ipa (docs/ipad/PLAN.md P2.3, P12.1; docs/DEVELOPMENT.md 3.96).
# macOS with Xcode.
#
#   make-ipa.sh <executable> <out.ipa> [version] [build number]
#
# Result: Payload/Electra.app (Info.plist, the compiled asset catalog with the icon, the CA bundle and fontconfig
# file of assets/ios) zipped as an .ipa. It is NOT signed: Sideloadly / AltStore sign it with the user's Apple ID when
# they install it. ST_ADHOC=1 signs ad hoc (a simulator run needs a signature on a bundle).
set -eu

die() { echo "make-ipa.sh: $*" >&2; exit 1; }

[ $# -ge 2 ] || die "usage: make-ipa.sh <executable> <out.ipa> [version] [build number]"
EXE=$1
OUT=$2
VERSION=${3:-0.1.0}
BUILD=${4:-1}
BUNDLE_ID=${ST_BUNDLE_ID:-az.electra.ipad}
NAME=Electra
[ -f "$EXE" ] || die "no executable $EXE"

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/electra-ipa.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Payload/$NAME.app"
mkdir -p "$APP"

cp "$EXE" "$APP/$NAME"
chmod 755 "$APP/$NAME"

sed -e "s|@EXECUTABLE@|$NAME|g" -e "s|@BUNDLE_ID@|$BUNDLE_ID|g" -e "s|@VERSION@|$VERSION|g" -e "s|@BUILD@|$BUILD|g" \
    "$HERE/Info.plist.in" >"$APP/Info.plist"

# The asset catalog: AppIcon (and the launch screen's colour). actool also writes the icon keys for Info.plist.
xcrun actool "$HERE/Assets.xcassets" --compile "$APP" --platform iphoneos --minimum-deployment-target 17.0 \
    --target-device ipad --app-icon AppIcon --output-partial-info-plist "$STAGE/partial.plist" >"$STAGE/actool.txt" ||
    { cat "$STAGE/actool.txt" >&2; die "actool failed"; }
/usr/libexec/PlistBuddy -c "Merge $STAGE/partial.plist" "$APP/Info.plist" >/dev/null 2>&1 || true
plutil -lint "$APP/Info.plist" >/dev/null

cp "$ROOT/assets/ios/cacert.pem" "$ROOT/assets/ios/fonts.conf" "$APP/"

[ "${ST_ADHOC:-}" != 1 ] || codesign --force --sign - "$APP"

rm -f "$OUT"
mkdir -p "$(dirname "$OUT")"
OUT_ABS=$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")
(cd "$STAGE" && zip -qry "$OUT_ABS" Payload)
echo "make-ipa.sh: $OUT ($(wc -c <"$OUT" | tr -d ' ') bytes)"
