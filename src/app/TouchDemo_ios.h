#pragma once
// Dev, iPadOS only (docs/ipad/PLAN.md P9): SHADETUBE_TOUCH_DEMO="<ms>:<step>;<ms>:<step>;…" plays scripted touches on
// the main window through uikit::TouchController::inject, the same path a finger takes (so touch mode, taps, scrolling
// and long presses run as on the device). Each step waits <ms> after the previous one. Steps (window DIPs):
//   tap X Y              a tap
//   tapw NAME [DY]       a tap in the visible part of the first shown widget whose class name contains NAME: its
//                        centre, or DY DIP below its visible top when DY is given
//   holdw NAME [DY]      the same place as tapw, held for 700 ms (hold)
//   pan X1 Y1 X2 Y2      a finger moving from (X1, Y1) to (X2, Y2) over 300 ms, then lifting (a scroll, a fling)
//   hold X Y             a 700 ms press without movement (the long press: context menu or song preview)
//   drag X1 Y1 X2 Y2     a long press at (X1, Y1) (700 ms), then a 600 ms move to (X2, Y2) and the lift (P9.3: songs
//                        dragged to the queue / a playlist, a queue row moved)
//   dragw FROM DY TO     a drag from the first shown widget named like FROM (its middle, DY below its top) to the middle
//                        of the last shown widget named like TO
//   dropwav X Y          writes a 3 s tone "Electra drop test.wav" and drops it at (X, Y) as a file from another app
//                        would be (uikit::dropFiles)
//   sharecard            saves a test card "Electra share test" as a share card would (share::exportCard, Save: the
//                        share sheet, P10.1)
//   presented / dismiss  logs the class of the view controller presented over the app ("nothing") / closes it
//   openurl URL          sysopen::url(URL)
//   netpath [A E C]      logs the network path NetworkWatch sees; with three 0/1 flags (available, expensive,
//                        constrained) hands it a made-up path first (P10.2: the simulator has no cellular)
//   localfiles           logs the "Yerel dosyalar" folders and the files the library found in them (P10.3)
//   tree NAME            logs how many widgets whose class name contains NAME are shown (menus and dialogs too), and each
//                        one's window rect
//   route SPEC           goes where --route SPEC would start ("search:<q>", "library", "settings", ...), or "nowplaying",
//                        "queue" / "queue-off" (the app's callback)
//   shot PATH            the window as a PNG (Window::renderToPng), logs "touch demo: shot PATH ok|failed"
// Every step logs "touch demo: <step> at (x, y) -> <class of the widget under the point>".
#include <functional>
#include <string>

namespace st::ui { class Window; }

namespace st::app::touchdemo {
void schedule(ui::Window& window, std::function<void(const std::string&)> route);
} // namespace st::app::touchdemo
