#!/bin/sh
# iOS build (docs/ipad/PLAN.md P2.1; docs/DEVELOPMENT.md 3.96): ./build-ios.sh [Debug|Release] [iphonesimulator|iphoneos] [target]
# Needs the libraries of tools/ios/build-deps.sh <sdk> (build/ios-deps/<sdk>/), cmake and ninja.
set -e
CONFIG=${1:-Debug}
SDK=${2:-iphonesimulator}
ROOT=$(cd "$(dirname "$0")" && pwd)
DEPS="${ST_IOS_DEPS:-$ROOT/build/ios-deps}/$SDK"
[ -d "$DEPS/lib/pkgconfig" ] || { echo "build-ios.sh: no libraries in $DEPS: run tools/ios/build-deps.sh $SDK" >&2; exit 1; }
DIR="build/ios-$SDK-$(echo "$CONFIG" | tr '[:upper:]' '[:lower:]')"
# pkg-config sees the iOS libraries only (LIBDIR, never PATH: the Mac's must not leak in).
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"
unset PKG_CONFIG_PATH
[ -f "$DIR/build.ninja" ] || cmake -S . -B "$DIR" -G Ninja -DCMAKE_BUILD_TYPE="$CONFIG" -DST_BUILD_TESTS="${ST_BUILD_TESTS:-ON}" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_MACOSX_BUNDLE=OFF -DCMAKE_PREFIX_PATH="$DEPS" \
    -DCMAKE_FIND_ROOT_PATH="$DEPS" -DOPENSSL_ROOT_DIR="$DEPS" -DOPENSSL_USE_STATIC_LIBS=ON -DST_IOS_DEPS="$DEPS"
cmake --build "$DIR" ${3:+--target "$3"} -- -k 0
