// iPadOS: the CA bundle's location (see CaBundle_ios.h).
#include "core/CaBundle_ios.h"

#include "core/Log.h"
#include "core/Paths.h"

#import <Foundation/Foundation.h>

#include <unistd.h>

#include <cstdlib>
#include <filesystem>
#include <vector>

namespace st::http {

namespace {

bool readable(const std::string& path) { return !path.empty() && ::access(path.c_str(), R_OK) == 0; }

std::string find() {
    std::vector<std::string> candidates;
    if (const char* env = std::getenv("SHADETUBE_CA_BUNDLE"); env && *env) candidates.emplace_back(env);
    @autoreleasepool {
        NSString* resources = NSBundle.mainBundle.resourcePath;   // the .app folder (the bundle has no Resources/ on iOS)
        if (resources.length > 0) candidates.emplace_back(std::string(resources.UTF8String) + "/cacert.pem");
    }
    // A command-line program (simctl spawn) has no bundle: its folder.
    const std::filesystem::path exe = paths::executable();
    if (!exe.empty()) candidates.emplace_back((exe.parent_path() / "cacert.pem").string());
    for (const std::string& c : candidates)
        if (readable(c)) return c;
    ST_LOG_WARN("http", "no CA bundle (cacert.pem): HTTPS certificates cannot be verified");
    return {};
}

} // namespace

const std::string& caBundlePath() {
    static const std::string path = find();   // thread-safe, once
    return path;
}

} // namespace st::http
