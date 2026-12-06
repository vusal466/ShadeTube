// iPadOS: the system proxy settings (see Proxy_ios.h). Needs the CFNetwork framework.
#include "core/Proxy_ios.h"

#include "core/Log.h"

#import <CFNetwork/CFNetwork.h>
#import <Foundation/Foundation.h>

#include <chrono>
#include <format>
#include <mutex>

namespace st::proxy {

namespace {

using Clock = std::chrono::steady_clock;

// The dictionary's keys are documented strings (CFProxySupport.h's kCFNetworkProxies* constants have these values).
struct Kind {
    NSString* enable;
    NSString* host;
    NSString* port;
    const char* scheme;
};

std::string read() {
    @autoreleasepool {
        CFDictionaryRef raw = CFNetworkCopySystemProxySettings();
        if (!raw) return {};
        NSDictionary* settings = CFBridgingRelease(raw);
        const Kind kinds[] = {
            {@"HTTPSEnable", @"HTTPSProxy", @"HTTPSPort", "http://"},
            {@"HTTPEnable", @"HTTPProxy", @"HTTPPort", "http://"},
            {@"SOCKSEnable", @"SOCKSProxy", @"SOCKSPort", "socks5h://"},
        };
        for (const Kind& k : kinds) {
            if (![settings[k.enable] boolValue]) continue;
            NSString* host = settings[k.host];
            const NSInteger port = [settings[k.port] integerValue];
            if (![host isKindOfClass:NSString.class] || host.length == 0 || port <= 0 || port > 65535) continue;
            const std::string h = host.UTF8String;
            const bool v6 = h.find(':') != std::string::npos;
            return std::format("{}{}{}{}:{}", k.scheme, v6 ? "[" : "", h, v6 ? "]" : "", static_cast<long>(port));
        }
        if ([settings[@"ProxyAutoConfigEnable"] boolValue]) {
            static std::once_flag once;
            std::call_once(once, [] {
                ST_LOG_WARN("proxy", "the system uses an automatic proxy configuration (PAC): not supported, going direct");
            });
        }
        return {};
    }
}

} // namespace

std::string iosSystemProxy() {
    static std::mutex m;
    static std::string cached;
    static Clock::time_point readAt{};
    std::lock_guard lock(m);
    if (readAt != Clock::time_point{} && Clock::now() - readAt < std::chrono::seconds(5)) return cached;
    readAt = Clock::now();
    cached = read();
    return cached;
}

} // namespace st::proxy
