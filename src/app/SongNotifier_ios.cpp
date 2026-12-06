// Song-change notification on iPadOS: none (docs/ipad/PLAN.md §3). The lock screen and Control Center show Now Playing
// instead (Smtc_ios.mm), and a notification for the app's own song would only repeat it. This file defines what the shared
// code calls (SongNotification.h's app part, AppContext.h's initSongNotifications, SettingsWidgets.h's row), all inert; the
// settings row is not built, so Ayarlar has no dead switch.
#if defined(ST_IOS) && ST_IOS
#include "app/AppContext.h"
#include "app/SettingsWidgets.h"
#include "app/SongNotification.h"

namespace st::app {

namespace songnotify {
void noteMediaControl() {}
} // namespace songnotify

void initSongNotifications() {}

void buildSongNotificationRow(ui::Column*, const std::function<void()>&) {}

} // namespace st::app
#endif
