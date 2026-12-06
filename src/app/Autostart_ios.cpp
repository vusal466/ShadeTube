// "Oturum açınca başlat" on iPadOS (Autostart.h's API): there is no autostart on iOS, so allowed() is false and every other
// call reports "nothing": Ayarlar does not show the row (SystemSettings.cpp builds none on iOS), and Commands' startup sync
// is skipped by allowed().
#if defined(ST_IOS) && ST_IOS
#include "app/Autostart.h"

namespace st::app::autostart {

bool allowed() { return false; }

std::wstring runKey() { return {}; }
std::wstring approvedKey() { return {}; }

std::wstring commandFor(const std::filesystem::path& exe) { return L"\"" + exe.wstring() + L"\" " + kFlag; }

std::optional<Parsed> parseCommand(std::wstring_view) { return std::nullopt; }

std::optional<std::wstring> read() { return std::nullopt; }
bool write(const std::filesystem::path&) { return false; }
bool remove() { return true; }   // no value is left
bool disabledByWindows() { return false; }
void clearWindowsDisabled() {}
bool sync(bool, const std::filesystem::path&) { return false; }

} // namespace st::app::autostart
#endif
