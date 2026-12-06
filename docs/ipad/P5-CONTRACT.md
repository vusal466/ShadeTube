# P5 contract: ui::Window on UIKit

Read `docs/ipad/PLAN.md` §0, §2, §4 and P5, `src/ui/WindowUikit.h` (the contract, do not change it), `src/ui/Window.h`
and `src/ui/Window_gtk.cpp` (the behaviour to reproduce; the UIKit window produces the same events for the same shared
widgets). Objective-C++ with ARC (`-fobjc-arc`), C++20, iPadOS 17+, no Mac to compile on: be exact with UIKit APIs and
check every call against what you know of the iOS 17 SDK; CI compiles it later (the parent pushes, you never run git).

Pieces and owners (a piece writes only its own files):

| Piece | Files |
|---|---|
| W window core | `src/ui/Window_uikit.mm` (+ `STCanvasView`, `STRootViewController`, `uikit::Access`, `uikit::setHostView`) |
| T touch | `src/ui/Touch_uikit.mm`, `src/ui/ScrollPhysics.{h,cpp}` (the pixel mode) |
| K keyboard | `src/ui/Keyboard_uikit.mm` |
| P platform services | `src/ui/Platform_uikit.mm`, `Clipboard_uikit.mm`, `FileDialog_uikit.mm`, `NativeMenu_uikit.mm` |
| E example app | `tests/ios/ui_gallery/` (main.mm, CMakeLists.txt), `tools/ios/` scripts it needs |

Rules: never edit another piece's file, the CMake files (the parent adds the sources) or `WindowUikit.h`; a change you need
in the contract goes into your final report. Desktop behaviour never changes: shared files only get inert additions.
Everything runs on the main thread. Log with `ST_LOG_*` (`core/Log.h`). A handler never lets a C++ exception escape into
UIKit (catch `std::exception`, log). The final report lists: the files written, any contract change wanted, what is not done
or not sure (APIs you could not verify), in a few lines.
