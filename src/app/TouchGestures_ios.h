#pragma once
// iPadOS swipe gestures (TouchGestures_ios.mm): the back swipe from the left edge, and the sidebar dragged narrower /
// wider (wide windows) or opened over the page (narrow windows). Installed once on the main window with its shell.
#if defined(ST_IOS) && ST_IOS
namespace st::ui { class Window; }

namespace st::app {
class Shell;

namespace gestures {
void install(ui::Window& window, Shell& shell);
} // namespace gestures
} // namespace st::app
#endif
