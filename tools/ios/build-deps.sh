#!/bin/sh
# Cross-compiles the libraries of the Linux / macOS build for iOS, static (docs/ipad/PLAN.md P1.1;
# docs/DEVELOPMENT.md 3.96). macOS with Xcode, plus: pkg-config, cmake, meson (with Python's "packaging" module for
# GLib), ninja.
#
#   build-deps.sh iphonesimulator|iphoneos [name...]     no names = everything, in order
#
# Result: build/ios-deps/<sdk>/{include,lib,lib/pkgconfig} (ST_IOS_DEPS moves build/ios-deps). Versions, checksums and
# URLs are in deps.lock. A library whose stamp matches its deps.lock line is skipped. On a failure the build system's
# log goes to ST_IOS_LOGS, if set.
set -eu

die() { echo "build-deps.sh: $*" >&2; exit 1; }

SDK=${1:-}
case "$SDK" in
iphonesimulator) MINFLAG=-mios-simulator-version-min= SUBSYSTEM=ios-simulator ;;
iphoneos) MINFLAG=-miphoneos-version-min= SUBSYSTEM=ios ;;
*) die "usage: build-deps.sh iphonesimulator|iphoneos [name...]" ;;
esac
shift

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
LOCK="$ROOT/tools/ios/deps.lock"
BASE=${ST_IOS_DEPS:-$ROOT/build/ios-deps}
PREFIX="$BASE/$SDK"
DOWNLOADS="$BASE/dl"
WORK="$BASE/work/$SDK"
IOS_MIN=17.0
ALL="libffi pcre2 proxy-libintl glib"

SYSROOT=$(xcrun --sdk "$SDK" --show-sdk-path)
CC=$(xcrun --sdk "$SDK" --find clang)
CXX=$(xcrun --sdk "$SDK" --find clang++)
AR=$(xcrun --sdk "$SDK" --find ar)
RANLIB=$(xcrun --sdk "$SDK" --find ranlib)
STRIP=$(xcrun --sdk "$SDK" --find strip)
ARCHFLAGS="-arch arm64 -isysroot $SYSROOT $MINFLAG$IOS_MIN"
JOBS=$(sysctl -n hw.ncpu)

# Only the libraries built here: the host's (Homebrew's) must never leak into an iOS build.
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
unset PKG_CONFIG_PATH

mkdir -p "$PREFIX/include" "$PREFIX/lib/pkgconfig" "$PREFIX/.stamps" "$DOWNLOADS" "$WORK"

# The fields of a library's line in deps.lock: version sha256 url.
locked() {
    awk -v n="$1" '$1 == n { print $2, $3, $4 }' "$LOCK"
}

sha_of() { shasum -a 256 "$1" | cut -d' ' -f1; }

# Downloads (once) and unpacks into $WORK/<name>.
unpack() {
    name=$1
    set -- $(locked "$name")
    version=$1 sha=$2 url=$3
    archive="$DOWNLOADS/$name-$version-$(basename "$url")"
    if [ ! -f "$archive" ] || [ "$(sha_of "$archive")" != "$sha" ]; then
        curl --proto '=https' --tlsv1.2 -fL --retry 3 -sS -o "$archive.part" "$url"
        [ "$(sha_of "$archive.part")" = "$sha" ] || die "$name: checksum mismatch for $url"
        mv "$archive.part" "$archive"
    fi
    rm -rf "${WORK:?}/$name"
    mkdir -p "$WORK/$name"
    tar -xf "$archive" -C "$WORK/$name" --strip-components=1
}

cross_file() {
    f="$WORK/cross.ini"
    flags="'-arch', 'arm64', '-isysroot', '$SYSROOT', '$MINFLAG$IOS_MIN'"
    cat >"$f" <<EOF
[binaries]
c = ['$CC', $flags]
objc = ['$CC', $flags]
cpp = ['$CXX', $flags]
objcpp = ['$CXX', $flags]
ar = '$AR'
ranlib = '$RANLIB'
strip = '$STRIP'
pkg-config = 'pkg-config'

[built-in options]
c_args = ['-I$PREFIX/include', '-Werror=unguarded-availability-new']
objc_args = ['-I$PREFIX/include', '-Werror=unguarded-availability-new']
cpp_args = ['-I$PREFIX/include']
objcpp_args = ['-I$PREFIX/include']
c_link_args = ['-L$PREFIX/lib']
objc_link_args = ['-L$PREFIX/lib']
cpp_link_args = ['-L$PREFIX/lib']
objcpp_link_args = ['-L$PREFIX/lib']

[properties]
needs_exe_wrapper = true
# In the SDK's libraries but not in iOS 17: a link test alone finds it.
has_function_pipe2 = false
pkg_config_libdir = '$PREFIX/lib/pkgconfig'

[host_machine]
system = 'darwin'
subsystem = '$SUBSYSTEM'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF
    echo "$f"
}

# meson_build <source dir> [options...]; never downloads subprojects (unpinned).
meson_build() {
    src=$1
    shift
    meson setup "$src/_build" "$src" --cross-file "$(cross_file)" --prefix "$PREFIX" --libdir lib \
        --buildtype release --default-library static --wrap-mode nofallback "$@"
    meson compile -C "$src/_build" -j "$JOBS"
    meson install -C "$src/_build" --no-rebuild >/dev/null
}

cmake_build() {
    src=$1
    shift
    cmake -S "$src" -B "$src/_build" -G Ninja -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_MIN" -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_SHARED_LIBS=OFF -DCMAKE_MACOSX_BUNDLE=OFF -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib "$@"
    cmake --build "$src/_build" -j "$JOBS"
    cmake --install "$src/_build" >/dev/null
}

build_libffi() {
    mkdir -p "$1/_build"
    (
        cd "$1/_build"
        # --build differs from --host so configure never tries to run an iOS binary on the Mac.
        ../configure --build=x86_64-apple-darwin --host=aarch64-apple-darwin --prefix="$PREFIX" \
            --disable-shared --enable-static --disable-docs --disable-multi-os-directory \
            CC="$CC" AR="$AR" RANLIB="$RANLIB" STRIP="$STRIP" \
            CFLAGS="$ARCHFLAGS -O2" CCASFLAGS="$ARCHFLAGS" LDFLAGS="$ARCHFLAGS" CPPFLAGS="$ARCHFLAGS"
        make -j "$JOBS" >/dev/null
        make install >/dev/null
    )
}

build_pcre2() {
    cmake_build "$1" -DPCRE2_BUILD_PCRE2GREP=OFF -DPCRE2_BUILD_TESTS=OFF -DPCRE2_SUPPORT_JIT=OFF
}

# A small libintl for GLib (iOS has none).
build_proxy_libintl() {
    meson_build "$1"
}

build_glib() {
    meson_build "$1" -Dtests=false -Dintrospection=disabled -Dnls=disabled -Dlibmount=disabled \
        -Dselinux=disabled -Dxattr=false -Dlibelf=disabled
}

save_logs() {
    [ -n "${ST_IOS_LOGS:-}" ] || return 0
    mkdir -p "$ST_IOS_LOGS"
    for log in "$WORK/$1/_build/meson-logs/meson-log.txt" "$WORK/$1/_build/config.log" \
        "$WORK/$1/_build/CMakeFiles/CMakeConfigureLog.yaml"; do
        [ ! -f "$log" ] || cp "$log" "$ST_IOS_LOGS/$SDK-$1-$(basename "$log")"
    done
}

CURRENT=
trap 'code=$?; [ "$code" -eq 0 ] || [ -z "$CURRENT" ] || save_logs "$CURRENT"' EXIT

[ $# -gt 0 ] || set -- $ALL
for lib in "$@"; do
    line=$(locked "$lib")
    [ -n "$line" ] || die "'$lib' is not in deps.lock"
    stamp="$PREFIX/.stamps/$lib"
    if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$line" ]; then
        echo "== $lib: up to date"
        continue
    fi
    echo "== $lib ($SDK)"
    CURRENT=$lib
    unpack "$lib"
    "build_$(echo "$lib" | tr - _)" "$WORK/$lib"
    echo "$line" >"$stamp"
    CURRENT=
done
