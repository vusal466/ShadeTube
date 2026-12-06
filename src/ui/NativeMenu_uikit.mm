// nativemenu::popup on iPadOS (ui/NativeMenu.h): the native popup menu is only for the mini player on Linux, which the iPad
// build does not have. A stub: the menu closes at once without a pick (chosen(0), later on the main queue, as the real one
// reports asynchronously).
#include "ui/NativeMenu.h"

#if defined(ST_IOS) && ST_IOS
#import <Foundation/Foundation.h>

#include "core/Log.h"

#include <exception>
#include <utility>

namespace st::ui::nativemenu {

void popup(Window* window, gfx::Point anchor, const std::vector<Item>& items, std::function<void(int id)> chosen) {
    (void)window;
    ST_LOG_DEBUG("ui", "nativemenu::popup is not available on iPadOS ({} items at {},{}): closed without a pick",
                 items.size(), anchor.x, anchor.y);
    if (!chosen) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        try {
            chosen(0);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "native menu handler failed: {}", e.what());
        } catch (...) {
            ST_LOG_ERROR("ui", "native menu handler failed");
        }
    });
}

} // namespace st::ui::nativemenu

#endif // ST_IOS
