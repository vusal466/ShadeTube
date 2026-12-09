// iPadOS: the app container's folders (see Paths.h; docs/ipad/PLAN.md P3.1). The iPad has no XDG directories: the
// library, session and accounts live in Application Support, disposable files in Caches (excluded from backups and
// purged by the system when space runs low), downloads in Documents (visible in the Files app: UIFileSharingEnabled).
#include "core/Paths.h"

#import <Foundation/Foundation.h>

#include <mach-o/dyld.h>   // _NSGetExecutablePath
#include <sys/stat.h>

#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>

namespace st::paths {

namespace fs = std::filesystem;

namespace {

constexpr char kFolder[] = "Electra";

fs::path ensure(fs::path p) {
    std::error_code ec;
    fs::create_directories(p, ec);
    return p;
}

// SHADETUBE_DATA_DIR (tests): every file in that one folder, laid out as on the other platforms.
const fs::path* overrideDir() {
    static const fs::path dir = [] {
        const char* v = std::getenv("SHADETUBE_DATA_DIR");
        return v && *v ? fs::path(v) : fs::path();
    }();
    return dir.empty() ? nullptr : &dir;
}

// <container>/<Library or Documents>/... of the user domain.
fs::path userDir(NSSearchPathDirectory directory) {
    @autoreleasepool {
        NSArray<NSString*>* found = NSSearchPathForDirectoriesInDomains(directory, NSUserDomainMask, YES);
        if (found.count > 0) return fs::path(found[0].UTF8String);
        return fs::path(NSHomeDirectory().UTF8String) / "Library";
    }
}

// A folder the system must not back up (iCloud / iTunes): caches and logs are made again.
fs::path ensureNoBackup(fs::path p) {
    ensure(p);
    @autoreleasepool {
        NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:p.c_str()] isDirectory:YES];
        [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    }
    return p;
}

} // namespace

const fs::path& appData() {
    static const fs::path dir = overrideDir() ? ensure(*overrideDir()) : ensure(userDir(NSApplicationSupportDirectory) / kFolder);
    return dir;
}

fs::path logDir() {
    if (overrideDir()) return ensure(appData() / "logs");
    return ensureNoBackup(userDir(NSLibraryDirectory) / "Logs" / kFolder);
}

fs::path cacheDir() {
    if (overrideDir()) return ensure(appData() / "cache");
    return ensureNoBackup(userDir(NSCachesDirectory) / kFolder);
}

fs::path imageCacheDir() { return ensure(cacheDir() / "images"); }

fs::path downloadsDir() {
    if (overrideDir()) return ensure(appData() / "downloads");
    return ensure(userDir(NSDocumentDirectory) / "Downloads");
}

fs::path settingsFile() { return appData() / "settings.json"; }

fs::path documentsDir() { return ensure(userDir(NSDocumentDirectory)); }

std::string rebaseContainer(const std::string& path) {
    static constexpr std::string_view kMarker = "/Containers/Data/Application/";
    // "<anything>/Containers/Data/Application/<UUID>": the prefix up to and with the container's folder, or "".
    const auto containerOf = [](std::string_view p) -> std::string_view {
        const size_t at = p.find(kMarker);
        if (at == std::string_view::npos) return {};
        const size_t start = at + kMarker.size();
        const size_t end = p.find('/', start);
        if (end == start) return {};
        return p.substr(0, end == std::string_view::npos ? p.size() : end);
    };
    static const std::string home = [] {
        @autoreleasepool { return std::string(NSHomeDirectory().UTF8String); }
    }();
    const std::string_view current = containerOf(home);
    const std::string_view old = containerOf(path);
    if (current.empty() || old.empty()) return path;
    // Same container ("/private/var" and "/var" name the same place on the device): only the folder name matters.
    const auto leaf = [](std::string_view c) { return c.substr(c.rfind('/') + 1); };
    if (leaf(old) == leaf(current)) return path;
    return std::string(current) + path.substr(old.size());
}

fs::path runtimeDir() {
    static const fs::path dir = [] {
        fs::path p;
        if (overrideDir()) {
            p = appData() / "run";
        } else {
            @autoreleasepool { p = fs::path(NSTemporaryDirectory().UTF8String) / kFolder; }
        }
        std::error_code ec;
        fs::create_directories(p, ec);
        ::chmod(p.c_str(), 0700);   // sockets and locks: this user only
        return p;
    }();
    return dir;
}

fs::path executable() {
    std::error_code ec;
    uint32_t size = 0;
    _NSGetExecutablePath(nullptr, &size);
    std::string buf(size, '\0');
    if (_NSGetExecutablePath(buf.data(), &size) != 0) return {};
    buf.resize(std::strlen(buf.c_str()));
    fs::path p = fs::canonical(buf, ec);
    return ec ? fs::path{} : p;
}

} // namespace st::paths
