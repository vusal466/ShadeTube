// iPadOS: fontconfig's configuration file (see FontConfig_ios.h).
#include "gfx/FontConfig_ios.h"

#include "core/Log.h"
#include "core/Paths.h"

#import <Foundation/Foundation.h>

#include <unistd.h>

#include <cstdlib>
#include <filesystem>
#include <string>
#include <vector>

namespace st::gfx {

void prepareFontconfigIos() {
    if (const char* env = std::getenv("FONTCONFIG_FILE"); env && *env) return;
    std::vector<std::string> candidates;
    @autoreleasepool {
        NSString* resources = NSBundle.mainBundle.resourcePath;
        if (resources.length > 0) candidates.emplace_back(std::string(resources.UTF8String) + "/fonts.conf");
    }
    const std::filesystem::path exe = paths::executable();
    if (!exe.empty()) candidates.emplace_back((exe.parent_path() / "fonts.conf").string());
    for (const std::string& c : candidates) {
        if (::access(c.c_str(), R_OK) == 0) {
            ::setenv("FONTCONFIG_FILE", c.c_str(), 0);
            return;
        }
    }
    ST_LOG_WARN("fonts", "no fonts.conf: fontconfig has no system fonts (CJK, emoji) to fall back to");
}

} // namespace st::gfx
