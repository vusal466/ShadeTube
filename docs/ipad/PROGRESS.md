# iPadOS port: progress

One row per task of `docs/ipad/PLAN.md` §5. Status: todo / doing / done / blocked.
Evidence = CI run URL, test output line, or screenshot artifact name.

| Task | Status | Date | Evidence | Not verified / notes |
|---|---|---|---|---|
| P0.1 Fork and branch | done | 2026-12-05 | vusal466/ShadeTube, branch `ipad-port`; remote `upstream` = shadesofdeath | |
| P0.2 iOS workflow skeleton | done | 2026-12-05 | https://github.com/vusal466/ShadeTube/actions/runs/47561517782: Xcode 26.6, iOS 26.5 iPad booted, `smoke: ok`, `home.png` | push-triggered; `workflow_dispatch` needs the file on `main` |
| P1.1 Dependencies build script | done | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47606376095: all 23 libraries for `iphonesimulator` and `iphoneos` (cache restored, stamps per recipe). In the iPad simulator: `deps: ok (glib 2.90.2, OpenSSL 3.5.10)`, curl 8.23.0 with nghttp2, libpng 1.6.59 / libjpeg-turbo / libwebp 1.6.0 / gdk-pixbuf 2.44.8, Pango 1.58.3 + cairo 1.18.6 draw "Electra əğış" with Bricolage Grotesque, 0 unknown glyphs (`screens/text.png`), ffmpeg 8.1.4 with libmp3lame encoder, ICU 78.3 (`az`: e < ə < f, `Mix 2` < `Mix 10`), `svg: ok (lunasvg 3.5.0)` (`screens/icon.png`) | not run on a device; the two SDKs' libraries are not wrapped into XCFrameworks (CMake picks the tree by SDK, P2.1); AV1 has no software decoder (no dav1d yet); ICU data is the full set (about 30 MB) |
| P1.2 Fonts and CA certificates | done | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47606376095: `GET https://music.youtube.com/ with the bundled CAs: No error, HTTP 200`; fontconfig matches `sans` and U+65E5 to system fonts (`/System/Library/Fonts/…`) with `assets/ios/fonts.conf` | simulator uses the Mac's system fonts; the iPad's `/System/Library/Fonts` is checked in P12.2 |
| P2.1 CMake toolchain and switches | done | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47611626656: `build-ios.sh Debug iphonesimulator` and `Release iphoneos` configure and build, 0 warnings | `ST_IOS` is defined as 0/1 for our targets; Windows / Linux / macOS CMake paths unchanged but not re-run by me (their workflows run on push to those branches only) |
| P2.2 Module lists | done (to lyrics) | 2026-12-06 | same run: st_core, st_catalog, st_musicbrainz, st_spotify, st_youtube, st_ytmusic, st_lyrics, quickjs-ng, YoutubeExplode, qrcodegen, Xiph libraries build for both SDKs | `ST_IOS_<module>` switches; audio, player, gfx, ui, recognize, video, app stay OFF until P4-P7; `ST_BUILD_TESTS` is forced OFF on iOS until P3 |
| P2.3 App bundle, Info.plist, make-ipa | done | 2026-12-06 | same run: `packaging/ios/make-ipa.sh` made `Electra-check.ipa` from a stand-in executable: Info.plist, `Assets.car` with AppIcon and LaunchBackground, icon PNGs, cacert.pem, fonts.conf (`logs/ipa-contents.txt`, `ipa-assets.txt`) | the icon is a placeholder (bolt in the app's accent colours); the .ipa is not installed anywhere yet |
| P3.1 Paths_ios | built, override tested | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47622951996: the 28 tests run with `SHADETUBE_DATA_DIR` (the override branch) | the container folders (Application Support, Caches, Logs, Documents) are not exercised by any test yet: first use in the app of P6 |
| P3.2 Secret_ios | built, derived key tested | 2026-12-06 | same run: tests use the derived-key path (`SHADETUBE_DATA_DIR`) | the Keychain path is untested (command-line programs have no Keychain entitlement; needs the app) |
| P3.3 GLib ↔ CFRunLoop main loop | done | 2026-12-06 | same run, `logs/runloop.txt`: `runloop: ok (10000 closures from 8 threads, 6 timers)` inside a real UIApplication (`tests/ios/runloop_app`, installed and launched in the iPad simulator) | not tested: a long-running load, backgrounding, the app under UIKit event load; `coreport_test` is not in the iOS list (needs `st_embed`) |
| P3.4 HTTP CA bundle, proxy | done | 2026-12-06 | same run: `sponsorblock_test` fetches `https://sponsor.ajay.app` with `assets/ios/cacert.pem`; `proxy_test` passes (SOCKS5 and HTTP) | `Proxy_ios.mm` (system proxy from CFNetwork) is built but not run; the system exceptions list is ignored; a PAC file is treated as direct |
| P3.5 Crash handler, memory stats | built | 2026-12-06 | compiled in the run above; `history_test`'s memory part ran (Mach `task_info`) | not tested: a real crash report from the app |
| P4.1 cairo/Pango/fontconfig on iOS | done | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47627340353: `st_gfx` builds for the simulator and `tests/ios/gfx/gfx_test` passes inside it (41 checks: text layout, trimming, wrapping, Offscreen canvas, PNG decode); screenshots `text-sheet.png`, `canvas.png` in the artifact `ios-simulator` | `FONTCONFIG_FILE` is set by `FontConfig_ios.mm` (bundle `fonts.conf`, else beside the executable); `ThemeSpec` uses `strtof` (floating `std::from_chars` is unavailable below iOS 26); also compiles for iphoneos (step Build (device)); not tested: CJK / emoji fallback in the app, Retina scale 2 text in a real window |
| P4.2 Icons_lunasvg | done | 2026-12-06 | same run: every icon of `assets/icons/24` renders non-empty; `gfx-icons.png` (all icons at 16/20/24, three colours) and `gfx-logo.png` (own colours, accent swapped to red and blue) look right | lunasvg 3.5.0 replaces librsvg; icons are re-rendered at device size and the last surface cached per icon; not compared pixel by pixel with librsvg output |
| P5.1 Surface and frames | done | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47635060969: `ui_gallery` (36 checks) paints through `Window_uikit.mm` (cairo frames shown as a CGImage layer, one CADisplayLink, frames on demand); screenshots `step-1..10` and `ui_gallery-final.png` in the artifact | partial frames are not done (always a full frame); no frame-time measurement yet (P13); `coveredByOthers()` is false |
| P5.2 Size, scale, insets | done (rotation untested) | 2026-12-06 | same run: window 1032 x 1376 DIP at scale 2; content starts below the status bar in `ui_gallery-final.png` (safe area insets) | rotation, Split View, Stage Manager resizing and the keyboard inset were not exercised; `prefersHomeIndicatorHidden` untested |
| P5.3 Touch → pointer model | done (injected input) | 2026-12-06 | same run: tap, 1:1 pan, inertial fling, press-and-hold context menu, slider drag keeping the touch, trackpad scroll, toast, modal dialog tap (`ui_gallery.txt`) | the checks inject touches through `TouchController::inject`, so UIKit own `touchesBegan` delivery, the hover / scroll recognizers, indirect-pointer buttons and the two-finger tap are built but never run; widgets that ignore pixel wheel deltas were guarded (Slider volume look, Knob, EQ band); an XCUITest is still wanted |
| P5.4 Keyboard and text input | built, partly tested | 2026-12-06 | same run: typed text and Backspace reach the text box (`merhaba ğüş` then `merhaba ğü`) | `STTextInputView` (UITextInput), the on-screen keyboard, IME marked text, hardware keys, UIKeyCommands and the keyboard inset compile but were not run; the IME preview is not shown in the widget (commit only) |
| P5.5 ui::sys on UIKit | built | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47635060969: compiled and linked (`Platform_uikit.mm`) | reduce motion, contrast, dark/light are read but not exercised; the Sistem theme in `App.cpp` still uses GTK (P6.3) |
| P5.6 Clipboard, file dialogs, native menu | built | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47635060969: compiled and linked | not run; `filedialog::save` returns a path in Documents/Exports (the document picker cannot export a file written later); picked files arrive as copies in the temporary inbox |
| P6.1 main_ios, scene delegate | built, runs in the simulator | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47662321647: `Electra` launched in the iPad simulator, connect screen screenshot `app-connect.png` (fonts, icons, top inset right) | classic AppDelegate, no scene manifest; rotation / Split View not exercised |
| P6.2 App::run, window chrome | built, runs in the simulator | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47662321647: Home screenshot after 15 s (`app-home-ytm.png`): title bar without caption buttons, sidebar, player bar | NowPlayingView / ConnectScreen / Display / Preview ignore bottom and left insets |
| P6.3 Gate desktop-only features | built | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47662321647: the whole app builds for simulator and device with zero errors | Smtc / AudioFocus / LoginWindow are stubs (P7, P8); `restartApp` text row gating not seen on a screen |
| P6.4 Lifecycle | built, Home with shelves shown | 2026-12-06 | https://github.com/vusal466/ShadeTube/actions/runs/47662321647: `--preview` with `openCatalog=ytmusic` seeded: Home with "New albums & singles" and "Trending" shelves from YouTube Music, real covers over the network | background/foreground/memory-warning hooks compiled but not driven; `g_dir_open_with_errno path != NULL` GLib-CRITICAL at startup (source unknown); the XCUITest search check is not done (P10) |
| P7.1 Audio output, AVAudioSession | todo | | | |
| P7.2 Decoding, streaming, downloads tests | todo | | | |
| P7.3 Smtc_ios (lock screen) | todo | | | |
| P7.4 AudioFocus_ios | todo | | | |
| P8.1 LoginWindow_ios | todo | | | |
| P12.1 IPA and install guide | todo | | | |
| P12.2 First device check | todo | | | needs the user's iPad |
| P9.1 Touch mode | todo | | | |
| P9.2 Layout at iPad sizes | todo | | | |
| P9.3 Drag and drop | todo | | | |
| P10.1 Open URLs, share sheet | todo | | | |
| P10.2 Network watch | todo | | | |
| P10.3 Downloads, local files | todo | | | |
| P10.4 Microphone recognition | todo | | | |
| P10.5 Phone remote, listen together | todo | | | |
| P10.6 Cast (optional) | todo | | | |
| P11 Video mode (optional) | todo | | | |
| P13 Performance | todo | | | |
| P9.4 Narrow layouts / iPhone (later) | todo | | | |

## Decisions (PLAN.md §1)

| # | Answer | Date |
|---|---|---|
| D1 name / bundle id | Electra, `az.electra.ipad` | 2026-12-05 |
| D2–D6 | defaults | |
