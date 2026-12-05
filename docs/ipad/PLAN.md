# ShadeTube → iPadOS port: the plan

This file is the work order for the agent (Claude Sonnet) that does the port. Read §0 first, then work through
the tasks of §5 **in order**, one task per session. Record every finished task in `docs/ipad/PROGRESS.md`.

---

## 0. How to work on this plan (rules for the agent)

1. **Goal**: the same app on iPad. Same C++ sources, same features, same pixels. Only the platform layer changes.
   Do not rewrite pages, widgets, the player, Spotify or YouTube code in another language or framework (no
   SwiftUI pages, no Kotlin).
2. **Never break the other platforms.** Windows, Linux and macOS must build exactly as before. Put new code in
   new `*_ios.cpp` / `*_ios.mm` files next to the existing `*_win` / `*_linux` / `*_mac` ones, listed per platform
   in the module's `CMakeLists.txt`. Small differences go behind `#if ST_IOS` (see task P2.2), never by editing
   the Linux path.
3. **Read before you write.** Each task names the existing files to copy from. `docs/DEVELOPMENT.md` documents
   every subsystem. Its section numbers are given as (§3.x); read the section before touching that subsystem. The
   macOS port (§3.88) is the closest model: iOS is "macOS with UIKit instead of GTK/AppKit".
4. **Objective-C++ with ARC** for Apple API files (`.mm`), as in `src/app/*_mac.mm`. C++20 elsewhere. Follow
   §4 (coding conventions) of DEVELOPMENT.md.
5. **No Mac on the developer machine.** The user works on Windows. Everything Apple builds on **GitHub Actions
   `macos-26` runners** (task P0.2). Your feedback loop is:
   push → workflow builds → runs tests in the iOS Simulator → uploads logs, PNG screenshots and the `.ipa`
   → read them with `gh run view` / `gh run download`. Keep CI runs short: build only what the task needs.
   If the user later says they have a Mac, the same scripts run locally.
6. **Definition of done for a task**: its acceptance check passes in CI (paste the evidence into
   PROGRESS.md: the run URL, the test output or the screenshot name). If you could not verify something, write
   that in PROGRESS.md under "Not verified". Never mark a task done on "it compiles" alone when the task says
   more.
7. **One task = one commit** (or a few), message `ios: <task id> <what>`, on branch `ipad-port`.
   Document what you did in a new DEVELOPMENT.md section **3.96 iPadOS port** (add sub-bullets per task, same
   style as §3.88).
8. **Stop and ask the user** when a task hits a decision listed in §1 that is still open. The same applies when
   something needs their Apple ID or device, or when a task turns out much bigger than described.

---

## 1. Decisions

| # | Decision | Default in this plan | Status |
|---|---|---|---|
| D1 | Product name and bundle id | **Electra** (`az.electra.ipad`); the logo is replaced. Keep `LICENSE` and the "This product includes software developed by shadesofdeath" acknowledgement. BSD-4-Clause §4 forbids using the ShadeTube name to promote a derived product without permission, so a distributed build must not be called ShadeTube. | confirmed by user 2026-12-05 |
| D2 | Devices | iPad only (`UIDeviceFamily = 2`), iPadOS **17.0+**, arm64 device + arm64 simulator. iPhone later (needs compact layouts, P9.4). | default |
| D3 | Window sizes | First release: full screen only (`UIRequiresFullScreen = YES`): landscape and portrait, no Split View / Slide Over. Narrow layouts come in P9.4. | default |
| D4 | Distribution | Unsigned `.ipa` from CI, installed from Windows with **Sideloadly** or **AltStore** using the user's free Apple ID (re-sign every 7 days). The App Store is not a target: guideline 5.2.3 (YouTube audio). | default |
| D5 | Rendering | CPU (cairo image surfaces, as on Linux/macOS) shown through a `CALayer`. Metal is a later optimisation (P13), only if profiling shows a need. | default |
| D6 | Dependencies | Cross-compile the Linux stack (GLib, cairo, Pango, HarfBuzz, fontconfig, FreeType, FFmpeg, libcurl, OpenSSL, ICU, gdk-pixbuf, image libraries) for iOS. GTK 4, WebKitGTK, libsecret, PulseAudio and D-Bus are **not** ported; UIKit/Apple code replaces them. librsvg (Rust) is replaced by **lunasvg** (C++). | default |

---

## 2. What ShadeTube is made of (read this before any task)

- ~225 000 lines of C++20 in `src/`, built with CMake + Ninja. Modules (`src/<name>/CMakeLists.txt` →
  static library `st_<name>`): `core`, `gfx`, `ui`, `audio`, `video`, `player`, `catalog`, `spotify`,
  `youtube`, `ytmusic`, `lyrics`, `musicbrainz`, `recognize`, `setup`, `app` (the executable).
- External code vendored in `external/`: YoutubeExplode (C++ YouTube client + nlohmann/json), quickjs-ng
  (runs YouTube's player JS for signatures; interpreter only, fine on iOS), miniaudio (audio output, has a
  Core Audio backend that works on iOS), libopus/opusfile/libvorbis/libogg (built-in decoders), qrcodegen.
- The UI is **not** native widgets. `st_ui` is ShadeTube's own widget toolkit; every pixel is drawn through
  `st_gfx` (`gfx::Canvas`, `gfx::TextLayout`, `gfx::Bitmap`). Back ends: Direct2D/DirectWrite (Windows),
  cairo/Pango (Linux, macOS). A platform only has to give a **window** (a surface to draw into, plus input
  events) and the system services.
- Platform split convention: `Foo.cpp` shared, `Foo_win.cpp` / `Foo_linux.cpp` / `Foo_mac.mm` per platform. CMake
  variables: `ST_LINUX` (POSIX/GLib/GTK path) and `ST_MAC` (set together with ST_LINUX on macOS, swaps in the
  `_mac` files). See the top-level `CMakeLists.txt` lines 10-30 and §3.83-3.88.
- Threads (§3.1): one UI thread runs GLib's default main context on Linux/macOS (`core/Dispatcher_linux.cpp`).
  Anything that touches widgets runs there; other threads use `st::Dispatcher::post`.

### 2.1 Every platform file and what iOS does with it

R = reuse the Linux/macOS file as is (maybe tiny `#if ST_IOS`), N = new `_ios` file, X = left out on iOS.

| Area | Linux/macOS file(s) | iOS | Notes |
|---|---|---|---|
| Main loop | `core/Dispatcher_linux.cpp` | R + N `core/GlibRunLoop_ios.mm` | GLib's main context driven from the UIKit CFRunLoop (P3.3) |
| Paths | `core/Paths_linux.cpp` | N `Paths_ios.mm` | app container: Application Support, Caches, Documents, tmp |
| Secrets | `core/Secret_linux.cpp` | N `Secret_ios.mm` | same AES-256-GCM blobs; master key in the Keychain |
| Resources | `core/Resources_linux.cpp` | R | assets embedded (`cmake/Assets.cmake`, Mach-O form exists) |
| HTTP | `core/Http_linux.cpp`, `Proxy_linux.cpp` | R | libcurl + OpenSSL; CA bundle shipped (P3.4); proxy "Sistem" reads `CFNetworkCopySystemProxySettings` |
| Text/Unicode | `core/Utf_linux.cpp`, `I18n.cpp` | R | GLib tables |
| Crash, memory | `CrashHandler_linux.cpp`, `MemoryStats_linux.cpp` | R / N | MemoryStats: `task_info` (check what macOS does today) |
| Canvas | `gfx/Canvas_cairo.cpp`, `Bitmap_cairo.cpp`, `Device_linux.cpp` | R | |
| Text | `gfx/Text_pango.cpp` | R | Pango + fontconfig + FreeType; bundled fonts (`assets/fonts`) |
| Icons | `gfx/Icons_rsvg.cpp` | N `Icons_lunasvg.cpp` | same API, SVG → 8-bit alpha masks per pixel size |
| Images | `gfx/ImageDecode_linux.cpp` | R | libjpeg-turbo, libpng, libwebp, gdk-pixbuf |
| Window | `ui/Window_gtk.cpp` (1 816 lines) | N `ui/Window_uikit.mm` | **the biggest task** (P5) |
| ui platform | `ui/Platform_gtk.cpp`, `Clipboard_gtk.cpp`, `FileDialog_gtk.cpp`, `NativeMenu_gtk.cpp` | N `*_uikit.mm` | UIPasteboard, UIDocumentPicker, UIMenu |
| Window chrome | `ui/MacChrome.mm` | X | no title bar buttons on iPad |
| Audio platform | `audio/Platform_linux.cpp` | R | the `__APPLE__` branches already exist (pipe events, QoS) |
| Audio output | `audio/MiniaudioOutput.cpp` | R + N `audio/AudioSession_ios.mm` | Core Audio backend; AVAudioSession category, interruptions |
| Decoding/net | `Decoder_linux`, `HttpStream_linux`, `ProgressiveBuffer_linux`, `LiveDecoder_linux` | R | FFmpeg + libcurl |
| Video | `video/*_linux.cpp` | R (P11) | FFmpeg software decode; VideoToolbox later |
| Media controls | `app/Smtc_mac.mm` | N `Smtc_ios.mm` (copy) | MPNowPlayingInfoCenter / MPRemoteCommandCenter exist on iOS; NSImage → UIImage |
| Headphones | `app/AudioFocus_mac.cpp` | N `AudioFocus_ios.mm` | AVAudioSession route-change and interruption notifications |
| Spotify login | `app/LoginWindow_mac.mm` | N `LoginWindow_ios.mm` | WKWebView in a modal view controller, same `LoginSpec` flow |
| Recognition | `recognize/Capture_mac.mm` | N `Capture_ios.mm` | microphone only (no system-audio tap on iOS) |
| Open URL/files | `app/SystemOpen_linux.cpp` | N `SystemOpen_ios.mm` | `UIApplication openURL:`; files → share sheet |
| Network watch | `app/NetworkWatch_linux.cpp` | N `NetworkWatch_ios.mm` | `nw_path_monitor` |
| Sockets/TLS | `SocketCompat_linux.h`, `NetStream_linux`, `WebSocketClient_linux`, `JamCrypto_linux` | R | POSIX + OpenSSL |
| Entry point | `app/main_linux.cpp` | N `app/main_ios.mm` | `UIApplicationMain`, scene delegate, then the same `App` start |
| Single instance | `app/Instance_linux.cpp` | N `Instance_ios.cpp` (stub) | always the only instance; `shadetube:` / `electra:` URLs arrive through the scene delegate |
| Tray, menus, autostart | `Tray_*`, `StatusNotifier_linux`, `MacMenu.mm`, `Autostart_*` | X | |
| Notifications | `SongNotifier_linux`, `MacNotify.mm` | X | the lock screen shows Now Playing |
| Installer/updater | `Installer_linux`, `Updater` install part | X / stub | update check may stay (opens the release page) |
| Discord | `DiscordRpc.cpp` | X | no IPC socket on iOS |
| WinShell | `WinShell_linux.cpp` | stub | |

Shared files that call GTK/GDK directly and need `#if ST_IOS` paths (P6.3): `app/App.cpp` (GtkSettings: theme,
fonts, animation switch), `app/LocalFilesPage.cpp`, `app/PlaylistEditing.cpp`, and the headers `app/Instance.h`,
`JamInvite.h`, `LoginWindow.h`, `SystemOpen.h`, `WinShell.h`, `Smtc.h`, `ui/Window.h`, `ui/Widget.h`,
`ui/Platform.h`, `ui/Clipboard.h`, `ui/FileDialog.h`, `ui/NativeMenu.h`, `core/Dispatcher.h`, `core/Secret.h`.
Find them again with:
`grep -rlE "\b(gtk|gdk|gsk)_[a-z_]+\(|Gtk[A-Z]|Gdk[A-Z]|webkit_|secret_password|g_dbus" src --include=*.cpp --include=*.h | grep -vE "_gtk|_linux|_mac"`.

---

## 3. Feature matrix on iPad

| Feature (README) | iPad | How |
|---|---|---|
| Spotify library, home feed, playlist edits, several accounts | yes | unchanged code; WKWebView login |
| YouTube Music catalog, search, artist/album pages, credits, concerts | yes | unchanged |
| Playback, gapless, crossfade/AutoMix, EQ, AutoEq, crossfeed, ReplayGain, tempo | yes | unchanged DSP; Core Audio output |
| Lyrics (synced, word-by-word, translation, romanization), share cards | yes | share cards through the share sheet |
| Radio, autoplay, radio builder, several queues, smart shuffle | yes | unchanged |
| Internet radio, podcasts, audiobooks | yes | unchanged |
| Downloads, song cache | yes | in the app's `Documents/Downloads` (visible in the Files app: `UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`) |
| Local files | partly | the app's own Documents folder, plus files picked/imported with the document picker; no free disk walk |
| Import/export playlists (M3U8/CSV/XSPF/JSON) | yes | UIDocumentPicker |
| Listen together (Jam), Blend | yes | MQTT over wss + OpenSSL |
| Phone remote | yes, foreground | local HTTP server; Local Network permission |
| Cast (Chromecast, DLNA, Sonos) | later (P10.6) | needs `NSLocalNetworkUsageDescription`, `NSBonjourServices`; raw SSDP multicast needs Apple's multicast entitlement → Bonjour (`NWBrowser`) for Cast, DLNA/Sonos maybe not |
| Song recognition | microphone only | no system-audio capture on iOS |
| Video mode / music video | later (P11) | FFmpeg; full screen inside the app |
| Mini player, tray, global hotkeys, autostart, Discord, WASAPI exclusive, installer, taskbar | no | hidden on iOS (no dead buttons) |
| Song-change notification | no | lock screen / Control Center Now Playing instead |
| Drag and drop | P9.3 | long-press drag inside the app; files from the Files app through UIDropInteraction |

---

## 4. Target architecture on iOS

```
UIApplicationMain (main_ios.mm)
 └─ SceneDelegate → one UIWindow → STRootViewController
      └─ STCanvasView (UIView, Window_uikit.mm)
           ├─ draws: ui::Window frame → cairo image surface (BGRA, device pixels)
           │         → CGImage (no copy, double-buffered) → self.layer.contents
           ├─ frames on demand: CADisplayLink paused unless a window needs a frame
           ├─ input: UITouch / UIPanGestureRecognizer / UILongPressGestureRecognizer /
           │         UIHoverGestureRecognizer / UIPress (hardware keys) / UITextInput (IME)
           │         → the same events Window_gtk.cpp produces (mouse msgs, wheel, KeyEvent, text)
           └─ safe area + keyboard insets → ui::Window content insets
GLib default main context  ←→  CFRunLoop of the main thread (GlibRunLoop_ios.mm)
App (src/app/App.cpp): unchanged logic, ST_IOS gates for desktop-only parts
Audio: AudioEngine → MiniaudioOutput (Core Audio / AudioUnit RemoteIO) ; AVAudioSession(.playback)
```

Background playback: `UIBackgroundModes = audio`. While audio plays in the background, the main thread and its
run loop keep running, so the GLib context (player timers, Dispatcher posts) keeps working. When paused in the
background, iOS suspends the app. That is fine; the queue/session saving that runs on quit must also run on
`sceneDidEnterBackground` (P6.4).

---

## 5. Tasks

Sizes: S ≤ ½ day, M ≈ 1-2 days, L ≈ 3-5 days for the agent, counting CI round trips.

### P0 — Repository and CI (do first)

**P0.1 (S) Fork and branch.** The user forks `shadesofdeath/ShadeTube` on GitHub (ask them; you need push
access for CI). Work on branch `ipad-port`, which already holds this plan. Add `docs/ipad/PROGRESS.md` (table:
task, status, date, evidence, not verified).
*Done when*: the branch is on the user's fork and `gh repo view` shows it.

**P0.2 (M) iOS workflow skeleton** `.github/workflows/ios.yml`:
- `runs-on: macos-26`; `workflow_dispatch` with an input `task` (which steps to run); `push` on `ipad-port`
  paths-filtered like `macos.yml`.
- Steps: checkout → restore the deps cache (P1) → configure/build → (later) simulator tests → upload artifacts
  (`logs/`, `screens/*.png`, `Electra.ipa`).
- Simulator helper `tools/ios/sim.sh`: `xcrun simctl create st-ipad "iPad Pro 13-inch (M4)"` (pick the newest
  iPad runtime that `xcrun simctl list runtimes` shows), boot, `install`, `launch --console-pty`,
  `io booted screenshot`, `spawn booted <test binary>` for command-line test programs.
*Done when*: a manual run prints `xcodebuild -version`, the simulator list, and boots an iPad simulator.

### P1 — Dependencies for iOS

**P1.1 (L) `tools/ios/build-deps.sh`**: builds static libraries for `arm64-apple-ios17.0` (`iphoneos`) and
`arm64-apple-ios17.0-simulator` (`iphonesimulator`) into `build/ios-deps/<sdk>/{include,lib,lib/pkgconfig}`.
Use meson cross files (`tools/ios/cross-iphoneos.ini`, `cross-iphonesimulator.ini`) for the meson projects
and the matching CMake toolchain flags (`-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=<sdk>
-DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0`) for CMake projects. Pin each version and
its SHA-256 in `tools/ios/deps.lock`. Order and switches:

| Library | Build | Key options |
|---|---|---|
| libffi, pcre2, proxy-libintl, zlib (SDK has one) | meson/cmake | static |
| GLib 2.82+ | meson | `-Ddefault_library=static -Dtests=false -Dintrospection=disabled -Dlibmount=disabled -Dselinux=disabled -Dxattr=false -Dnls=disabled` (gio is needed) |
| OpenSSL 3 | `Configure ios64-xcrun` / `iossimulator-xcrun` | `no-shared no-tests` |
| libcurl 8 | cmake | `--with-openssl`, no `libpsl`/`brotli` unless needed, HTTP/2 via nghttp2 (check what Linux builds use) |
| libpng, libjpeg-turbo, libwebp | cmake | static |
| FreeType, HarfBuzz, FriBiDi, fontconfig (+expat) | meson | fontconfig: `-Dcache-build=disabled -Dtests=disabled` |
| pixman, cairo | meson | `-Dquartz=disabled -Dxlib=disabled -Dpng=enabled -Dfreetype=enabled -Dfontconfig=enabled` (the image backend is all we use) |
| Pango | meson | `-Dintrospection=disabled -Dfontconfig=enabled -Dcairo=enabled` |
| gdk-pixbuf | meson | `-Dintrospection=disabled -Dman=false -Dbuiltin_loaders=png,jpeg -Dgio_sniffing=false` |
| ICU 76+ | configure, two passes (host tools, then cross with `--with-cross-build`) | data packaged as `.dat` or static data lib |
| FFmpeg 7.1/8 | configure | `--enable-cross-compile --target-os=darwin --arch=arm64 --disable-programs --disable-doc --enable-pic --disable-everything` then enable only the demuxers/decoders/parsers/muxers the Linux build actually uses: mov/mp4, matroska/webm, ogg, mp3, aac, flac, wav, hls, alac, opus, vorbis, h264, vp9, av1 (dav1d optional), `swresample`, `swscale`; mp3 encoding needs `libmp3lame` (build it too) |
| lunasvg | cmake (or vendor into `external/lunasvg`, like miniaudio) | static |

Then wrap each `.a` into an XCFramework (`xcodebuild -create-xcframework`), or keep the two trees and let CMake
pick by SDK. Reference recipes, if a library will not cross-compile: GStreamer's **Cerbero** builds GLib,
cairo, Pango, fontconfig, gdk-pixbuf and OpenSSL for iOS; copy its patches and flags, but do not depend on
Cerbero.
*Done when*: the CI job caches `build/ios-deps` (key = hash of `deps.lock` + scripts). A tiny C program
links `glib-2.0 pangocairo fontconfig libcurl libavformat icu-uc` and runs in the simulator (`simctl spawn`),
printing every library's version.

**P1.2 (S) Fonts and CA certificates**: ship `cacert.pem` (Mozilla bundle, pinned version, in
`assets/ios/`). fontconfig needs a `fonts.conf` in the app bundle that points at the folder where
`Text_pango.cpp` writes the bundled fonts (see `g_fontDir` there) and at `/System/Library/Fonts` for fallback
(CJK, emoji).
*Done when*: P1.1's test program fetches `https://music.youtube.com` with the bundled CA file and lists a
fontconfig match for "Sans" and for a CJK sample.

### P2 — CMake for iOS

**P2.1 (M) Toolchain and switches.** In the top-level `CMakeLists.txt`, add before the `elseif(APPLE)` branch:
`if(CMAKE_SYSTEM_NAME STREQUAL "iOS")` → `ST_LINUX ON`, `ST_MAC OFF`, new `ST_IOS ON`, `ST_APPLE ON`. Also
set `ST_APPLE ON` in the macOS branch. Pass `-DST_IOS=1` (or 0) to every target, and force-include
`src/compat/mac/MacCompat.h` on iOS too (same glibc shims; check that each shim compiles against the iOS SDK).
Use the Xcode generator for the app:
`cmake -S . -B build/ios -G Xcode -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0
-DCMAKE_OSX_ARCHITECTURES=arm64 -DST_BUILD_TESTS=ON -DST_IOS_DEPS=build/ios-deps`, with Ninja for the libraries
if it is faster. Add `build-ios.sh [Debug|Release] [iphoneos|iphonesimulator] [target]` (like `build-mac.sh`).
`pkg-config` finds the deps through `PKG_CONFIG_LIBDIR=build/ios-deps/<sdk>/lib/pkgconfig` (LIBDIR, not PATH:
the host's must never leak in).
**P2.2 (S)** Module lists: in each `src/<module>/CMakeLists.txt`, under `if(ST_IOS)`, use the `_ios` files of
§2.1 instead of the GTK/D-Bus/PulseAudio/WebKit ones. Make modules build one by one: `ST_IOS_<module>`
switches, like `ST_LINUX_<module>` (§3.83). Order: core, catalog, musicbrainz, spotify, youtube, ytmusic,
lyrics, audio, player, gfx, ui, recognize, video, app.
**P2.3 (S)** App bundle: `packaging/ios/Info.plist.in` (D1 name/id, `UIDeviceFamily` 2,
`UIRequiresFullScreen` YES, `UIBackgroundModes` audio, `UISupportedInterfaceOrientations~ipad` all four,
`UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`, `NSMicrophoneUsageDescription`,
`NSLocalNetworkUsageDescription`, `CFBundleURLTypes` for `electra:` (and `shadetube:` links),
`UILaunchStoryboardName` or `UILaunchScreen` dict, `ITSAppUsesNonExemptEncryption` NO); an asset catalog with
the app icon (1024 px from D1's logo); `packaging/ios/make-ipa.sh` (Payload/Electra.app → zip → `.ipa`, built
with `CODE_SIGNING_ALLOWED=NO`).
*Done when (P2 total)*: in CI `build-ios.sh Debug iphonesimulator st_core` and then every library through
`st_lyrics` builds. Windows/Linux/macOS workflows still pass.

### P3 — core on iOS

**P3.1 (S) `core/Paths_ios.mm`**: same functions as `Paths_linux.cpp`; data = `Application Support/Electra`,
settings in the same folder, cache = `Library/Caches/Electra`, logs = `Library/Logs/Electra` (or
`Caches/logs`), downloads = `Documents/Downloads`, runtime/sockets = `NSTemporaryDirectory()`.
`SHADETUBE_DATA_DIR` keeps working (tests). Mark Caches as excluded from backup.
**P3.2 (S) `core/Secret_ios.mm`**: start from `Secret_linux.cpp`, keep the blob format, but keep the master key
in the Keychain (`kSecClassGenericPassword`, service = bundle id, account = profile id,
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). Tests: `useDerivedKeyOnly` stays for test programs.
**P3.3 (M) `core/GlibRunLoop_ios.mm`, the main loop**: UIKit owns the main thread's CFRunLoop, so GLib's
default main context must be driven from it. Port the approach of GTK 4's macOS backend
(`gdk/macos/gdkmacoseventsource.c`, LGPL; read it, do not copy it): before the run loop sleeps
(`kCFRunLoopBeforeWaiting` observer) run `g_main_context_prepare/query`. A helper thread `poll()`s GLib's fds
(this includes the wakeup fd that `g_main_context_wakeup` from `Dispatcher::post` on other threads writes to).
When one is ready, or GLib's timeout ends, it wakes the main run loop (`CFRunLoopSourceSignal` +
`CFRunLoopWakeUp`), whose source then runs `check/dispatch`. `Dispatcher::pump` (tests) keeps iterating GLib
directly. `App::run`'s "sleep in the main context" becomes a no-op on iOS; its timed work moves to GLib
timeouts (P6.2).
*Done when*: `coreport_test` and the GLib-timer parts of the core tests pass under `simctl spawn`, and a test
posting 10 000 closures from 8 threads plus `postDelayed` timers runs them all in order on the main thread
inside a running `UIApplication` (a small test app target, `tests/ios/runloop_app`).
**P3.4 (S) HTTP**: `Http_linux.cpp` sets `CURLOPT_CAINFO` to the bundled `cacert.pem` on iOS
(`http::prepareCurl` is the one place). Proxy "Sistem" → `CFNetworkCopySystemProxySettings` instead of
GNOME's settings (`Proxy_linux.cpp`, `#if ST_IOS`). Network change → P10.2.
**P3.5 (S)** `CrashHandler_linux.cpp` / `MemoryStats_linux.cpp`: make them compile on iOS (mach `task_info`
for memory if macOS does not already).
*Done when (P3)*: the offline tests of §3.83's list (`accounts altsource coreport credits links lyrics
matching musicbrainz proxy scrobble ytmusic` …) build for the simulator and pass under `simctl spawn` with
`SHADETUBE_DATA_DIR` set; `tools/ios/run-tests.sh` runs them in CI and fails on any failure.

### P4 — gfx on iOS

**P4.1 (S)** Build `Canvas_cairo`, `Bitmap_cairo`, `Text_pango`, `ImageDecode_linux`, `Device_linux` for iOS.
`Text_pango.cpp` registers the bundled fonts with fontconfig; point `FONTCONFIG_FILE` at the bundled
`fonts.conf` before the first fontconfig call (as `main_linux.cpp` does on macOS with
`FONTCONFIG_PATH/FILE`).
**P4.2 (M) `gfx/Icons_lunasvg.cpp`**: same interface as `Icons_rsvg.cpp` (read it fully). Rasterise each
SVG of `assets/icons/<size>` at the requested pixel size into an 8-bit alpha mask (lunasvg renders ARGB; take
the alpha channel). Results must match rsvg closely. Add a Linux-only test that renders every icon with both
back ends and compares masks (mean absolute difference ≤ 2/255; list any outliers in PROGRESS.md).
*Done when*: `uiport_test` (§3.84) passes in the simulator and its PNGs (`SHADETUBE_UIPORT_SHOTS`) uploaded
from CI look the same as the Linux ones (same layouts; small anti-aliasing differences are fine).

### P5 — `ui::Window` on UIKit (the core of the port)

Read `ui/Window.h`, `ui/Window_gtk.cpp` (1 816 lines), `ui/Platform.h`, `ui/Platform_gtk.cpp` and §3.3, §3.28,
§3.84 completely before starting. `Window_uikit.mm` implements the same `Window` contract that `Window_gtk.cpp`
implements, and produces the same input events for the shared widget code.

**P5.1 (M) Surface and frames.** `STCanvasView : UIView` per `ui::Window` (the main window = the root view;
other `ui::Window`s such as dialogs or popups that are separate windows on desktop → child views covering the
root, or overlays; check how GTK creates them and map each kind). Frame image = the view's bounds ×
`traitCollection.displayScale`, a cairo image surface (`CAIRO_FORMAT_ARGB32`, premultiplied BGRA). Two
images alternating, as `Gtk::spare` (§3.84). Show a frame: `CGImageCreate` over the surface's pixels with a
`CGDataProvider` that does not copy, `kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little`, then
`layer.contents = image` in a `CATransaction` with actions disabled. Frames on demand: one `CADisplayLink`
(`preferredFrameRateRange` 60/120 Hz) unpaused only while some window needs a frame, which is the same rule as
the GLib frame source in `Window_gtk.cpp`. Partial frames (`invalidateAfterShown(ms, area)`) can come later
(P13). `renderToPng` / `--screenshot` must work. The CI screenshot step depends on it.
**P5.2 (S) Size, scale, insets.** Window size changes (rotation, later Split View) → the same resize path as
GTK's `size-allocate`. DIPs = points. Safe area (`safeAreaInsets`: the status bar, the home indicator) is
exposed as content insets. The app's title bar row starts below the status bar, and the player bar ends above
the home indicator, with the backdrop drawn behind both. `prefersHomeIndicatorAutoHidden` during Now Playing
full screen. Status bar style follows the theme (light text on dark themes).
**P5.3 (L) Touch → the existing pointer model.** Keep the shared widgets unchanged by producing mouse events:
- One finger: down → `WM_LBUTTONDOWN`-equivalent at the touch point (after hover-move to it), move → mouse
  move, up → button up. Use the same event structs/handlers `Window_gtk.cpp` feeds. A tap = down+up.
- Pan (one finger moving more than ~10 pt before 150 ms ends the tap) on scrollable content → **scrolling,
  not dragging**: send the deltas as wheel/precise deltas into `ScrollPhysics` (§3.28) with a "direct
  manipulation" flag (content follows the finger 1:1, no smoothing), and on release start an inertial fling
  with the pan velocity (UIScrollView-like deceleration 0.998/ms). Add that flag and fling to
  `ui/ScrollPhysics` behind `#if ST_IOS` or a runtime `touch` input kind, and keep the desktop behaviour
  unchanged. Cancel the pending press when a pan starts.
  Horizontal pans on horizontal shelves (Home cards, §3.34) scroll those shelves.
- Long press (0.45 s, no movement) → `Window::onHold` (song preview, §3.30) when the widget asks for hold,
  else the context menu at that point (what right-click does). Two-finger tap → right-click too.
- Sliders, the seek bar, the volume knob, the sidebar splitter, list reordering: these are drag gestures in the
  widgets. A widget that captures the mouse on press keeps the touch (no scrolling). Check `Widget::onMouseDown`
  capture handling in `Window_gtk.cpp`.
- Pinch: ignore at first (UI scale stays in Settings).
- Apple Pencil = touch; Magic Keyboard / mouse trackpad: `UIHoverGestureRecognizer` → mouse moves (hover
  states work), `UIPanGestureRecognizer` with `allowedScrollTypesMask = UIScrollTypeMaskAll` → wheel
  deltas (desktop behaviour), secondary click (`buttonMask`) → right-click. Pointer shape stays the system's.
**P5.4 (M) Keyboard and text.**
- Hardware keys: `pressesBegan/Ended` → `KeyEvent` with Windows VK codes (the same table GTK uses: look at
  `Window_gtk.cpp`'s keyval → VK mapping), modifiers ⌘ = Ctrl as on macOS (`commandAsCtrl`, §3.88), ⌥ = Alt.
  Shortcut labels as on macOS. ⌘-key shortcuts also as `UIKeyCommand`s on the root view controller, so the
  iPad's ⌘-hold overlay lists the main ones (play/pause, search ⌘K/⌘F, next/previous, like).
- Text: the root view adopts `UITextInput` (needed for IME: Turkish, Azerbaijani, CJK marked text, dictation)
  while a `TextBox`/`TextEdit` has focus; `becomeFirstResponder` shows the on-screen keyboard,
  `resignFirstResponder` hides it. Map `insertText`/`deleteBackward`/`setMarkedText` to what GTK's input method
  hands the widgets (`commit`, `preedit-changed`). Turn off autocorrection/autocapitalisation in search fields.
- Keyboard frame (`UIKeyboardWillChangeFrameNotification`) → bottom inset, so focused fields and dialogs stay
  visible.
**P5.5 (S) `ui/Platform_uikit.mm`** (`ui::sys`): key/button state, `keyChar`, reduce motion
(`UIAccessibilityIsReduceMotionEnabled` + its notification) for the animation switch, dark/light from
`UITraitCollection` for the "Sistem" theme (followed live), double-tap time, drag threshold. Add
`ui::sys::touchFirst()` (true on iPad when the last input was touch). P9 uses it.
**P5.6 (S) `Clipboard_uikit.mm`** (UIPasteboard; reading stays asynchronous, as on Linux),
**`FileDialog_uikit.mm`** (UIDocumentPickerViewController: open = `forOpeningContentTypes`, copy into the app or use
a security-scoped URL; save = write to a temp file, then `forExportingURLs`; folder = `UTTypeFolder` with a
security-scoped bookmark), **`NativeMenu_uikit.mm`** (only used by the mini player on Linux: a stub is fine).
*Done when (P5)*: a `ui_gallery` test app (reuse `uiport_test`'s gallery window: menu, toast, dialog, a long
list, a text box, a slider) runs in the simulator. CI drives it with `xcrun simctl io booted` and an XCUITest
(`tests/ios/UiGalleryUITests`: tap, long-press, swipe-scroll, type text, rotate) and uploads screenshots after
each step. The list scrolls with inertia, the text box takes typed text, the slider moves, and the long press
opens the menu.

### P6 — The app on iOS

**P6.1 (M) `app/main_ios.mm`**: `UIApplicationMain` with an `AppDelegate` and a `SceneDelegate` (one scene).
`scene:willConnectToSession:` creates the `UIWindow` and root view controller, then runs what
`main_linux.cpp` does before the window: logging, paths, settings, `Dispatcher::init`, the GLib run loop hook
(P3.3), then `App` creation. Command-line flags (`--screenshot <ms>`, `--sandbox`, dev flags §5.3) come from
`NSProcessInfo.arguments` (`simctl launch … -- --screenshot 4000`) and from environment variables.
`scene:openURLContexts:` → the handler `Instance` gives for `--open-link`.
**P6.2 (M) `App::run` and the window chrome.** `App::run`'s loop does not exist on iOS: its periodic work
(housekeeping, media-controls timeline, SponsorBlock, dev switches) runs from GLib timeouts started in `App`
startup under `#if ST_IOS`. The title bar keeps its content (back/forward, search, account switcher, ...)
but gets no caption buttons and no drag region; `leadingCaptionWidth()` = 0. Quit is not a user action on iOS:
hide "Çıkış" entries.
**P6.3 (M) Gate desktop-only features** (`#if ST_IOS`, and in Settings no dead rows, §3.84 "Gated on
Linux" is the model): mini player, tray rows, close/start to tray, autostart, global hotkeys, Discord, the
updater's install, installer/uninstall, taskbar, exclusive mode, "show in folder", the song notification,
"always on top", system-sound recognition, GTK theme/font reading in `App.cpp` (use UIKit's font size? no: keep
the app's own fonts; read only dark/light and reduce-motion). Fix `LocalFilesPage.cpp` / `PlaylistEditing.cpp`
GTK/GDK uses (gdk-pixbuf stays; `GdkTexture`/clipboard parts go through the P5.6 helpers).
**P6.4 (S) Lifecycle**: `sceneDidEnterBackground` → do what quit does to persist state (settings, queue,
window state, listen-together session) without quitting; `sceneWillEnterForeground` → refresh (network
check, Spotify token). Memory warning → the same release hooks a hidden window runs (§3.84 Device release hooks,
image caches trimmed).
*Done when (P6)*: the full app launches in the simulator from CI with a sandbox profile, the connect screen
shows (screenshot), "Explore without Spotify › YouTube Music" opens Home with shelves (screenshot after
`--screenshot 15000`), and a search via an XCUITest shows results.

### P7 — Audio and media controls

**P7.1 (M) Output.** Build miniaudio with the Core Audio backend on iOS (`MA_ENABLE_COREAUDIO`; miniaudio
handles RemoteIO). New `audio/AudioSession_ios.mm`: before the first output opens, set the
`AVAudioSession` category `.playback` (mode default, no mixing) and activate it. Then:
- interruption began → pause (the same path as a call in §3.70); ended with `.shouldResume` → resume;
- route change `oldDeviceUnavailable` (headphones out, Bluetooth gone) → pause, like `AudioFocus` does;
- media services reset → rebuild the output.
`SHADETUBE_AUDIO_BACKEND=null` keeps working for tests. The device list in Settings shows only "System"
(iOS chooses the route; add an `AVRoutePickerView`-style button next to it later).
**P7.2 (S)** Decoding, HTTP streaming, the song cache, live radio, downloads (MP3 via libmp3lame): reuse the
Linux files. Run the audio tests of §3.85 (`audio codecs downloads liveaudio playback preview tempo` …)
with the null backend in the simulator.
**P7.3 (M) `app/Smtc_ios.mm`** from `Smtc_mac.mm`: `MPNowPlayingInfoCenter` (title, artists, album,
artwork as `MPMediaItemArtwork` from a UIImage, duration, elapsed, rate), `MPRemoteCommandCenter` (play, pause,
toggle, next, previous, change playback position, like = `likeCommand`, shuffle/repeat). Mind the note in
§3.88 about blocks capturing C++ references.
**P7.4 (S) `app/AudioFocus_ios.mm`**: headphones/Bluetooth from `AVAudioSession.currentRoute` outputs
(`AVAudioSessionPortHeadphones`, `BluetoothA2DP`, `BluetoothLE`, `BluetoothHFP`, `AirPlay`) for the
"personal device" logic of §3.70 (headphone EQ per device, pause on unplug).
*Done when (P7)*: in the simulator a YouTube Music song plays (log shows position advancing and the output
format). On a real iPad (needs the user: P12) sound plays, keeps playing with the screen locked, the lock
screen shows cover/title and its buttons work, and unplugging headphones pauses.

### P8 — Sign-in windows

**P8.1 (M) `app/LoginWindow_ios.mm`** from `LoginWindow_mac.mm`: a `UINavigationController` presented
modally (`UIModalPresentationFormSheet` large detent or full screen) with a `WKWebView`, a non-persistent
`WKWebsiteDataStore` per login, the `LoginSpec` (start URL, cookie URL, names, whole jar or one value) read
from `WKHTTPCookieStore` after each navigation and cookie change (`WKHTTPCookieStoreObserver`), Cancel
button. Spotify's Google/Apple/Facebook buttons may refuse to work inside a web view, so say so on the connect
screen (iOS wording), and the existing "Çerezle giriş yap" (cookie paste, §3.5) stays. YouTube Music history
sign-in (§3.89) uses the same window.
*Done when*: `login_test`'s local fake page flow passes in the simulator (XCUITest taps the fake login button;
the app receives the fake `sp_dc`), and the user confirms a real Spotify sign-in on their iPad.

### P9 — iPad experience

The desktop UI is already scalable (§3.25 interface scale and list density, §3.27 sidebar rail) and has a
compact Now Playing (§3.40). Most of this phase is making hover-only things reachable by touch and making
targets big enough.
**P9.1 (M) Touch mode.** When `ui::sys::touchFirst()` is true:
- defaults on first run: list density "comfortable", interface scale so that row height ≥ 44 pt;
- hover-only affordances (a row's play button and "⋯", card play buttons, the volume slider popup,
  scrollbars appearing on hover, tooltips) must work without hover: show row "⋯" buttons always (or on
  selection), a tap on a card's cover opens the page and the play button stays visible, tooltips off;
- audit every widget that has a hover-only path: `grep -rn "hover" src/ui src/app | grep -v "//"` and list
  them in PROGRESS.md with how each is handled;
- text-selection and double-click behaviours: a double tap = double click.
**P9.2 (M) Layout at iPad sizes.** The desktop minimum is 960 DIP wide (§3.29). iPad landscape is 1024-1376 pt,
portrait 744-1032 pt. For widths below 960, start with the sidebar as the icon rail (§3.27) and the compact
player bar, and check every page at 744 × 1133 (iPad mini portrait), 820 × 1180, 1032 × 1376 portrait and the
landscape sizes. Fix overflows page by page (screenshots from CI for each size: add
`--window-size WxH` or simulator models to the CI matrix). Queue, friend and lyrics panels: overlay instead of a
side column below ~1000 pt.
**P9.3 (M) Drag and drop.** Long-press-then-move on a song row starts the existing in-app drag (§3.15: ghost,
targets, drop into playlist/queue), and on a playlist/queue row it reorders. Files dropped from other apps
(Files, Slide Over) → `UIDropInteraction` → `onFilesDropped` with copied file paths.
**P9.4 (L, later)** Narrow layouts for Split View / Slide Over (≥ 320 pt) and for iPhone: a bottom-tab
navigation variant of the shell. Do this only after P12 ships; then set `UIRequiresFullScreen` to NO.

### P10 — System services

**P10.1 (S) `SystemOpen_ios.mm`**: URLs → `openURL:options:completionHandler:`. Files → share sheet
(`UIActivityViewController`), "show in folder" hidden. Share cards (§3.37), year in review and exports → share
sheet with the PNG/file.
**P10.2 (S) `NetworkWatch_ios.mm`**: `nw_path_monitor` → the same callback (and `http::networkChanged()`);
metered = `nw_path_is_expensive` / `is_constrained`.
**P10.3 (S) Downloads and local files**: downloads in `Documents/Downloads`; "Local files" scans
`Documents` (plus folders the user added through the picker, kept as security-scoped bookmarks). Check
`local::FstabMounts` and other Linux mount logic compile to no-ops.
**P10.4 (S) `recognize/Capture_ios.mm`**: microphone through miniaudio's Core Audio capture at 16 kHz mono,
permission through `AVAudioApplication requestRecordPermission`; switch the session category to
`.playAndRecord` only while listening, back to `.playback` after. System-sound mode hidden.
**P10.5 (S)** Phone remote and listen together: run them while the app is in the foreground or playing
audio in the background. Local Network permission prompt comes on first use.
**P10.6 (M, optional)** Cast: Chromecast discovery through Bonjour (`NWBrowser` for `_googlecast._tcp`)
instead of raw mDNS sockets. DLNA/Sonos (SSDP multicast) need the multicast entitlement, so leave them hidden
on iOS unless the user gets it.

### P11 — Video mode (optional, after P12)

Reuse `video/*_linux.cpp` (FFmpeg software decode, §3.85). Add FFmpeg's `videotoolbox` hwaccel for H.264/HEVC
if CPU is too high. The video window becomes a full-screen in-app view (no separate window). Picture-in-picture
is out of scope.

### P12 — Packaging and first install

**P12.1 (S)** CI produces `Electra-<version>.ipa` (unsigned, Release, `iphoneos`) and attaches it to the
workflow run. `packaging/ios/README.md`: how to install from Windows with Sideloadly (Apple ID, 7-day
re-sign, trust the developer profile in Settings › General › VPN & Device Management) or AltStore.
**P12.2 (S) First device check with the user** (they run it, you give a checklist): launch, sign in to
Spotify, play from library, lock screen controls, headphones unplug, download a song and play it in airplane
mode, rotate, keyboard typing in search (on-screen and Magic Keyboard), long-press preview, import a playlist
file from Files. Write the results into PROGRESS.md.

### P13 — Performance and polish (after P12)

Profile on the device (Instruments is Mac-only; use the app's own `SHADETUBE_FRAME_STATS=1` log, §3.84).
Targets: scrolling a 5 000-song list at 60 fps on an M1 iPad, Now Playing full screen ≥ 30 fps, idle 0 % CPU.
Options in order: partial frames (P5.1's deferred part), avoid the per-frame `CGImage` creation (IOSurface-
backed buffers), then a Metal texture upload path (D5).

---

## 6. Testing summary

| Level | What | Where |
|---|---|---|
| Unit/offline tests | the existing `tests/<module>` programs, unchanged, built for the simulator | `simctl spawn` in CI (`tools/ios/run-tests.sh`) |
| UI smoke | `--screenshot` PNGs of connect screen, Home, Search, Album, Artist, Now Playing, Settings at each iPad size, both themes | CI artifacts; compare against Linux screenshots of the same pages |
| Interaction | XCUITests: gallery (P5), app flows (search, play, queue, lyrics, settings) | CI simulator |
| Device | P12.2 checklist | user's iPad |

Keep Linux CI green after every task: the shared-code edits (`#if ST_IOS`, ScrollPhysics touch mode,
Icons_lunasvg) must not change Linux/Windows behaviour.

---

## 7. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| A dependency does not cross-compile (GLib, fontconfig, ICU are the usual ones) | blocks P1 | Cerbero's iOS recipes and patches; for ICU use the `--with-cross-build` two-pass build |
| GLib ↔ CFRunLoop integration bugs (missed wake-ups, timers late) | UI stalls | P3.3 stress test; compare to GTK's macOS event source |
| CPU rendering too slow at 2× on large iPads | low frame rate | measure at P6; P13 options |
| Touch on a mouse-designed UI feels wrong | usability | P9 audit, user testing on the device |
| YouTube changes (bot checks, signature) | playback fails | same code as desktop: pull upstream fixes (§8) |
| Free Apple ID signing expires every 7 days | app stops opening | AltStore auto-refresh, or a paid developer account (1 year) |
| Spotify web login inside WKWebView blocked for Google sign-in | some users can't log in | email/code login, cookie paste |
| BSD-4-Clause §4 (name) | legal | D1: own name, keep the license and acknowledgement |

---

## 8. Keeping up with upstream

ShadeTube is developed actively. Keep `ipad-port` mergeable: never reformat or move shared code, keep iOS
changes in `_ios` files and small `#if ST_IOS` blocks. Merge `upstream/main` into `ipad-port` at the start of each
phase (`git remote add upstream https://github.com/shadesofdeath/ShadeTube.git`), fix conflicts, rerun CI.

---

## 9. Order and rough size

P0 (2 d) → P1 (5-8 d) → P2 (2-3 d) → P3 (3-4 d) → P4 (2-3 d) → P5 (8-12 d) → P6 (4-5 d) → P7 (3-4 d) →
P8 (2 d) → P12 first install (1 d) → P9 (5-8 d) → P10 (3-5 d) → P11, P13, P9.4 as wanted.
About 6-9 weeks of agent work, most of it in P1 and P5.
