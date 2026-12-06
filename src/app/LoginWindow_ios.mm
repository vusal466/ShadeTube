// LoginWindow on iPadOS (see LoginWindow.h): STUB until P8.
//
// TODO(P8): a UINavigationController presented modally with a WKWebView in a non-persistent WKWebsiteDataStore per login,
// the LoginSpec's cookies read from WKHTTPCookieStore after each navigation and cookie change (loginCookies() in
// LoginWindow.h), a Cancel button; LoginWindow_mac.mm is the model (docs/ipad/PLAN.md P8.1).
//
// Until then every sign-in ends at once, as if the user had closed the window: onDone("") on the next turn of the main
// loop. App::startLogin then offers "Çerezle giriş yap" (the cookie pasted from a browser), so the app stays usable.
#if defined(ST_IOS) && ST_IOS
#include "app/LoginWindow.h"

#include "core/Dispatcher.h"
#include "core/Log.h"

namespace st::app {

void LoginWindow::open(void* /*parent*/, std::wstring /*userDataDir*/, std::function<void(std::string)> onDone) {
    ST_LOG_INFO("spotify", "login: the sign-in window is not on iPadOS yet (P8); reporting a cancelled login");
    if (onDone) st::Dispatcher::post([onDone = std::move(onDone)]() mutable { onDone(std::string{}); });
}

void LoginWindow::open(void* /*parent*/, std::wstring /*userDataDir*/, LoginSpec spec, std::function<void(std::string)> onDone) {
    ST_LOG_INFO(spec.logTag, "login: the sign-in window is not on iPadOS yet (P8); reporting a cancelled login");
    if (onDone) st::Dispatcher::post([onDone = std::move(onDone)]() mutable { onDone(std::string{}); });
}

} // namespace st::app
#endif
