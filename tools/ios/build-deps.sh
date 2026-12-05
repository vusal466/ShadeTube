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
SCRIPT="$ROOT/tools/ios/build-deps.sh"
LOCK="$ROOT/tools/ios/deps.lock"
BASE=${ST_IOS_DEPS:-$ROOT/build/ios-deps}
PREFIX="$BASE/$SDK"
DOWNLOADS="$BASE/dl"
WORK="$BASE/work/$SDK"
IOS_MIN=17.0
# In build order.
ALL="libffi pcre2 proxy-libintl glib openssl nghttp2 curl libpng libjpeg-turbo libwebp expat freetype harfbuzz fribidi
    fontconfig pixman cairo pango gdk-pixbuf icu lame ffmpeg lunasvg"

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

# zlib is the SDK's own, which ships no .pc file; libpng's, FreeType's and others name it.
zlib_version=$(awk -F'"' '/^#define ZLIB_VERSION / { print $2; exit }' "$SYSROOT/usr/include/zlib.h")
[ -n "$zlib_version" ] || die "no ZLIB_VERSION in the SDK's zlib.h"
printf 'Name: zlib
Description: zlib of the iOS SDK
Version: %s
Libs: -lz
Cflags:
' "$zlib_version"     >"$PREFIX/lib/pkgconfig/zlib.pc"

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
        -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_FIND_ROOT_PATH="$PREFIX" \
        -DCMAKE_C_FLAGS=-Werror=unguarded-availability-new "$@"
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

build_openssl() {
    case "$SDK" in
    iphonesimulator) target=iossimulator-arm64-xcrun ;;
    *) target=ios64-xcrun ;;
    esac
    (
        cd "$1"
        ./Configure "$target" "$MINFLAG$IOS_MIN" no-shared no-tests no-apps no-docs \
            --prefix="$PREFIX" --libdir=lib --openssldir="$PREFIX/ssl"
        make -j "$JOBS" >/dev/null
        make install_sw >/dev/null
    )
}

build_nghttp2() {
    cmake_build "$1" -DENABLE_LIB_ONLY=ON -DBUILD_STATIC_LIBS=ON -DBUILD_TESTING=OFF -DENABLE_DOC=OFF
}

# HTTP and HTTPS (OpenSSL, HTTP/2). The CA bundle is the app's own (P1.2): never a path of the build machine.
build_curl() {
    cmake_build "$1" -DCURL_USE_OPENSSL=ON -DUSE_NGHTTP2=ON -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF \
        -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DUSE_LIBIDN2=OFF \
        -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF -DCURL_DISABLE_LDAP=ON \
        -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none -DHAVE_PIPE2=0
}

build_libpng() {
    cmake_build "$1" -DPNG_SHARED=OFF -DPNG_TESTS=OFF -DPNG_TOOLS=OFF -DPNG_FRAMEWORK=OFF
}

build_libjpeg_turbo() {
    cmake_build "$1" -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DENABLE_SHARED=OFF -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF \
        -DWITH_TESTS=OFF
}

build_libwebp() {
    cmake_build "$1" -DWEBP_BUILD_ANIM_UTILS=OFF -DWEBP_BUILD_CWEBP=OFF -DWEBP_BUILD_DWEBP=OFF \
        -DWEBP_BUILD_GIF2WEBP=OFF -DWEBP_BUILD_IMG2WEBP=OFF -DWEBP_BUILD_VWEBP=OFF -DWEBP_BUILD_WEBPINFO=OFF \
        -DWEBP_BUILD_WEBPMUX=OFF -DWEBP_BUILD_EXTRAS=OFF
}

build_expat() {
    cmake_build "$1" -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF \
        -DEXPAT_BUILD_DOCS=OFF -DEXPAT_SHARED_LIBS=OFF
}

build_freetype() {
    meson_build "$1" -Dharfbuzz=disabled -Dbrotli=disabled -Dbzip2=disabled -Dpng=enabled -Dtests=disabled
}

build_harfbuzz() {
    meson_build "$1" -Dglib=enabled -Dfreetype=enabled -Dcairo=disabled -Dgobject=disabled -Dicu=disabled \
        -Dtests=disabled -Ddocs=disabled -Dutilities=disabled -Dbenchmark=disabled -Dintrospection=disabled
}

build_fribidi() {
    meson_build "$1" -Ddocs=false -Dtests=false -Dbin=false
}

build_fontconfig() {
    meson_build "$1" -Dtests=disabled -Ddoc=disabled -Dtools=disabled -Dcache-build=disabled -Dnls=disabled
}

build_pixman() {
    meson_build "$1" -Dtests=disabled -Ddemos=disabled
}

# The image backend is all the app draws with.
build_cairo() {
    meson_build "$1" -Dtests=disabled -Dpng=enabled -Dfreetype=enabled -Dfontconfig=enabled -Dglib=enabled \
        -Dquartz=disabled -Dxlib=disabled -Dxcb=disabled -Dzlib=enabled -Dspectre=disabled -Dtee=disabled \
        -Dsymbol-lookup=disabled
}

build_pango() {
    meson_build "$1" -Dintrospection=disabled -Dfontconfig=enabled -Dfreetype=enabled -Dcairo=enabled \
        -Dbuild-testsuite=false -Dbuild-examples=false -Dman-pages=false -Ddocumentation=false -Dxft=disabled \
        -Dsysprof=disabled -Dlibthai=disabled
}

build_gdk_pixbuf() {
    meson_build "$1" -Dintrospection=disabled -Dman=false -Dtests=false -Dinstalled_tests=false \
        -Ddocumentation=false -Dbuiltin_loaders=all -Dtiff=disabled -Dgio_sniffing=false
}

# ICU builds twice: its data is generated by its own tools, so those are first built for the Mac (once, for both SDKs).
build_icu() {
    host="$BASE/work/icu-host"
    version=$(locked icu | cut -d' ' -f1)
    if [ "$(cat "$host/.done" 2>/dev/null)" != "$version" ]; then
        rm -rf "${host:?}"
        mkdir -p "$host/build"
        cp -R "$1/source" "$host/source"
        (
            cd "$host/build"
            ../source/configure --disable-shared --enable-static --disable-tests --disable-samples
            make -j "$JOBS" >/dev/null
        )
        echo "$version" >"$host/.done"
    fi
    mkdir -p "$1/_build"
    (
        cd "$1/_build"
        ../source/configure --build=x86_64-apple-darwin --host=aarch64-apple-darwin --prefix="$PREFIX" \
            --libdir="$PREFIX/lib" --with-cross-build="$host/build" --disable-shared --enable-static \
            --disable-tools --disable-tests --disable-samples --disable-extras --disable-icuio \
            --with-data-packaging=static CC="$CC" CXX="$CXX" AR="$AR" RANLIB="$RANLIB" CFLAGS="$ARCHFLAGS -O2" \
            CXXFLAGS="$ARCHFLAGS -O2" LDFLAGS="$ARCHFLAGS"
        make -j "$JOBS" >/dev/null
        make install >/dev/null
    )
}

# MP3 encoding for downloads (through libavcodec, as on Linux).
build_lame() {
    mkdir -p "$1/_build"
    (
        cd "$1/_build"
        ../configure --build=x86_64-apple-darwin --host=aarch64-apple-darwin --prefix="$PREFIX" \
            --libdir="$PREFIX/lib" --disable-shared --enable-static --disable-frontend --disable-decoder \
            CC="$CC" AR="$AR" RANLIB="$RANLIB" CFLAGS="$ARCHFLAGS -O2" LDFLAGS="$ARCHFLAGS"
        make -j "$JOBS" >/dev/null
        make install >/dev/null
    )
}

# Only what the app plays, downloads and shows (software decoders, no network: HTTP is the app's own). LGPL parts only.
build_ffmpeg() {
    mkdir -p "$1/_build"
    (
        cd "$1/_build"
        ../configure --prefix="$PREFIX" --libdir="$PREFIX/lib" --enable-cross-compile --target-os=darwin \
            --arch=arm64 --sysroot="$SYSROOT" --cc="$CC" --cxx="$CXX" --ar="$AR" --ranlib="$RANLIB" \
            --host-cc=/usr/bin/clang --pkg-config=pkg-config --pkg-config-flags=--static \
            --extra-cflags="$ARCHFLAGS -I$PREFIX/include -Werror=unguarded-availability-new" \
            --extra-ldflags="$ARCHFLAGS -L$PREFIX/lib" \
            --enable-static --disable-shared --enable-pic --disable-programs --disable-doc --disable-debug \
            --disable-autodetect --enable-pthreads --enable-zlib --disable-network --disable-avdevice \
            --disable-avfilter --disable-everything --enable-libmp3lame --enable-protocol=file,pipe \
            --enable-demuxer=aac,aiff,asf,flac,h264,hls,matroska,mov,mp3,mpegts,ogg,wav \
            --enable-decoder=aac,aac_latm,alac,av1,flac,h264,mp1,mp1float,mp2,mp2float,mp3,mp3float,opus,vorbis \
            --enable-decoder=vp9,wmapro,wmav1,wmav2,pcm_alaw,pcm_f32le,pcm_mulaw,pcm_s16be,pcm_s16le,pcm_s24be \
            --enable-decoder=pcm_s24le,pcm_s32le,pcm_u8,mjpeg,png \
            --enable-parser=aac,aac_latm,av1,flac,h264,mpegaudio,opus,vorbis,vp9 \
            --enable-muxer=mp3 --enable-encoder=libmp3lame \
            --enable-bsf=aac_adtstoasc,extract_extradata,h264_mp4toannexb,vp9_superframe_split
        make -j "$JOBS" >/dev/null
        make install >/dev/null
    )
}

# Draws the SVG icons instead of librsvg (Rust).
build_lunasvg() {
    cmake_build "$1" -DLUNASVG_BUILD_EXAMPLES=OFF -DUSE_SYSTEM_PLUTOVG=OFF
}

# What a library's stamp records: its deps.lock line and a checksum of how it is built, so a changed recipe rebuilds
# it (and only it) from a restored cache.
recipe_of() {
    locked "$1"
    awk -v f="build_$(echo "$1" | tr - _)() {" '
        $0 == "cross_file() {" || $0 == "meson_build() {" || $0 == "cmake_build() {" || $0 == f { on = 1 }
        on { print }
        $0 == "}" { on = 0 }' "$SCRIPT" | cksum
}

save_logs() {
    [ -n "${ST_IOS_LOGS:-}" ] || return 0
    mkdir -p "$ST_IOS_LOGS"
    for log in "$WORK/$1/_build/meson-logs/meson-log.txt" "$WORK/$1/_build/config.log" \
        "$WORK/$1/_build/CMakeFiles/CMakeConfigureLog.yaml" "$WORK/$1/_build/ffbuild/config.log"; do
        [ ! -f "$log" ] || cp "$log" "$ST_IOS_LOGS/$SDK-$1-$(basename "$log")"
    done
}

CURRENT=
trap 'code=$?; [ "$code" -eq 0 ] || [ -z "$CURRENT" ] || save_logs "$CURRENT"' EXIT

[ $# -gt 0 ] || set -- $ALL
for lib in "$@"; do
    [ -n "$(locked "$lib")" ] || die "'$lib' is not in deps.lock"
    recipe=$(recipe_of "$lib")
    stamp="$PREFIX/.stamps/$lib"
    if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$recipe" ]; then
        echo "== $lib: up to date"
        continue
    fi
    echo "== $lib ($SDK)"
    CURRENT=$lib
    unpack "$lib"
    "build_$(echo "$lib" | tr - _)" "$WORK/$lib"
    echo "$recipe" >"$stamp"
    CURRENT=
done
