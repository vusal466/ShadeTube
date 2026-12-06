// app/Installer on iPadOS: there is no install of our own (the .ipa is installed by Sideloadly / AltStore / the App Store
// tooling and removed from the Home Screen), so the app never shows "Kurulu" / "Uygulamayı kaldır" (installedExe is empty)
// and cannot start itself again (iOS has no way to launch a process or to relaunch the app). What the shared code still calls:
// the running exe's location, the command-line check, "start this exe" (fails), "start it once this process has exited"
// (dropped), uninstall (logged). The Windows-only parts of Installer.h have no definition here: using one is a link error on
// purpose, as on Linux.
#if defined(ST_IOS) && ST_IOS
#include "app/Installer.h"

#include "core/Log.h"
#include "core/Paths.h"
#include "core/Utf.h"

#include <crt_externs.h>

#include <cwctype>

namespace st::app::installer {

namespace fs = std::filesystem;

namespace {
constexpr const char* kTag = "install";
}

Locations locations() {
    Locations l;
    l.exe = paths::executable();
    l.dir = l.exe.parent_path();
    return l;
}

std::optional<fs::path> installedExe() { return std::nullopt; }
bool runningInstalled() { return false; }
void refreshRegistration() {}

void uninstall(bool) { ST_LOG_WARN(kTag, "uninstall: the app is removed from the Home Screen on iPadOS"); }

void launchAfterExit(const fs::path&, std::wstring) { ST_LOG_WARN(kTag, "starting a process after exit is not possible on iPadOS"); }

bool launch(const fs::path&, const std::wstring&) {
    ST_LOG_WARN(kTag, "starting a process is not possible on iPadOS");
    return false;
}

// The flag is among the arguments the process was started with (simctl launch ... -- --screenshot 4000).
bool hasArg(std::wstring_view flag) {
    const int argc = *_NSGetArgc();
    char** argv = *_NSGetArgv();
    for (int i = 1; i < argc; ++i) {
        const std::wstring arg = toWide(argv[i] ? argv[i] : "");
        if (arg.size() != flag.size()) continue;
        bool same = true;
        for (size_t k = 0; k < arg.size() && same; ++k) same = std::towlower(arg[k]) == std::towlower(flag[k]);
        if (same) return true;
    }
    return false;
}

bool otherInstanceRunning() { return false; }

} // namespace st::app::installer
#endif
