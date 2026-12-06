// Tray on iPadOS (see Tray.h): there is no notification area. The object exists so the shared App code stays as it is;
// added() stays false, so "close to tray" / "start in tray" never apply, shownInDesktop() is false (Ayarlar leaves the
// tray rows out) and balloon() only logs (App::toast shows a toast in the main window instead; nothing runs while the
// window is hidden on iOS).
#if defined(ST_IOS) && ST_IOS
#include "app/Tray.h"

#include "core/Log.h"
#include "core/Utf.h"

#include <exception>

namespace st::app {

struct Tray::Impl {};

bool Tray::shownInDesktop() { return false; }

Tray::Tray(bool) : impl_(std::make_unique<Impl>()), accent_(0xDDFF47) { tip_ = L"ShadeTube"; }

Tray::~Tray() = default;

void Tray::run(const std::function<void()>& fn) const {
    try {
        fn();
    } catch (const std::exception& e) {
        ST_LOG_ERROR("tray", "command threw: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("tray", "command threw");
    }
}

void Tray::setTooltip(const std::wstring& tip) { tip_ = tip; }

void Tray::balloon(const std::wstring& title, const std::wstring&, bool) {
    ST_LOG_DEBUG("tray", "notification not shown (no tray on iPadOS): {}", toUtf8(title));
}

void Tray::setDarkMenus(bool) {}
void Tray::setAccent(uint32_t rgb) { accent_ = rgb; }

} // namespace st::app
#endif
