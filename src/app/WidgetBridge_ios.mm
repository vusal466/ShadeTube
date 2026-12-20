// iPadOS Home Screen widgets, the app's side: see WidgetBridge_ios.h. The widget reads the same files in
// packaging/ios/widgets/WidgetData.swift (state.json's keys are listed there).
#if defined(ST_IOS) && ST_IOS
#include "app/WidgetBridge_ios.h"

#include "app/AppContext.h"
#include "app/Instance.h"
#include "core/Dispatcher.h"
#include "core/Log.h"
#include "core/Utf.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <format>
#include <set>
#include <vector>

extern "C" void st_widgets_reload(void);   // WidgetReload_ios.swift

namespace st::app::widgets {

namespace {

constexpr const char* kTag = "widgets";
constexpr const char* kFallbackGroup = "group.az.electra.ipad";
constexpr size_t kRecents = 8;
constexpr CGFloat kCoverSide = 360;   // px: the large widget's cover is 76 pt, the medium's up to 140 pt

struct Recent {
    std::string title, artist, cover, link;
};

struct State {
    bool tried = false;
    NSURL* dir = nil;   // <group container>/widget; nil without an App Group
    std::string group;
    bool has = false;   // a song is shown
    NowPlaying now;
    int64_t positionAt = 0;   // unix ms of now.positionMs
    std::string cover;        // covers/<hash>.jpg of `now` once saved
    std::vector<Recent> recents;
    bool reloadPending = false;
};

State& st() {
    static State s;
    return s;
}

NSString* ns(const std::string& s) { return [NSString stringWithUTF8String:s.c_str()] ?: @""; }

std::string str(id o) { return [o isKindOfClass:NSString.class] ? std::string([(NSString*)o UTF8String] ?: "") : std::string(); }

int64_t unixMs() { return static_cast<int64_t>([NSDate date].timeIntervalSince1970 * 1000.0); }

// The first application group the provisioning profile grants (Sideloadly / AltStore may rename it), else the one the
// ad hoc signature names (make-ipa.sh, packaging/ios/Electra.entitlements).
std::string groupId() {
    NSString* path = [NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"];
    NSData* data = path ? [NSData dataWithContentsOfFile:path] : nil;
    NSString* text = data ? [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] : nil;
    if (!text) return kFallbackGroup;
    NSRange key = [text rangeOfString:@"<key>com.apple.security.application-groups</key>"];
    if (key.location == NSNotFound) return kFallbackGroup;
    NSRange open = [text rangeOfString:@"<array>" options:0 range:NSMakeRange(NSMaxRange(key), text.length - NSMaxRange(key))];
    if (open.location == NSNotFound) return kFallbackGroup;
    NSRange close = [text rangeOfString:@"</array>" options:0 range:NSMakeRange(NSMaxRange(open), text.length - NSMaxRange(open))];
    if (close.location == NSNotFound) return kFallbackGroup;
    NSString* body = [text substringWithRange:NSMakeRange(NSMaxRange(open), close.location - NSMaxRange(open))];
    for (NSString* part in [body componentsSeparatedByString:@"<string>"]) {
        NSRange end = [part rangeOfString:@"</string>"];
        if (end.location == NSNotFound) continue;
        NSString* id_ = [[part substringToIndex:end.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([id_ hasPrefix:@"group."]) return id_.UTF8String;
    }
    return kFallbackGroup;
}

std::string coverName(const std::string& url) {
    uint64_t h = 1469598103934665603ull;   // FNV-1a
    for (unsigned char c : url) h = (h ^ c) * 1099511628211ull;
    return std::format("covers/{:016x}.jpg", h);
}

NSURL* folder() {
    State& s = st();
    if (s.tried) return s.dir;
    s.tried = true;
    s.group = groupId();
    NSURL* container = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:ns(s.group)];
    if (!container) {
        ST_LOG_INFO(kTag, "no App Group container for {}: the widgets stay empty", s.group);
        return nil;
    }
    s.dir = [container URLByAppendingPathComponent:@"widget" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:[s.dir URLByAppendingPathComponent:@"covers" isDirectory:YES]
                           withIntermediateDirectories:YES
                                            attributes:nil
                                                 error:nil];
    // The recent songs of the last run.
    if (NSData* data = [NSData dataWithContentsOfURL:[s.dir URLByAppendingPathComponent:@"state.json"]]) {
        id o = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray* list = [o isKindOfClass:NSDictionary.class] ? ((NSDictionary*)o)[@"recents"] : nil;
        if ([list isKindOfClass:NSArray.class])
            for (id r in list) {
                if (![r isKindOfClass:NSDictionary.class] || s.recents.size() >= kRecents) continue;
                NSDictionary* d = r;
                Recent item{str(d[@"title"]), str(d[@"artist"]), str(d[@"cover"]), str(d[@"link"])};
                if (!item.title.empty()) s.recents.push_back(std::move(item));
            }
    }
    ST_LOG_INFO(kTag, "App Group {}: {} ({} recent songs)", s.group, s.dir.path.UTF8String, s.recents.size());
    return s.dir;
}

bool exists(const std::string& rel) {
    NSURL* dir = folder();
    return dir && !rel.empty() && [NSFileManager.defaultManager fileExistsAtPath:[dir URLByAppendingPathComponent:ns(rel)].path];
}

void scheduleReload() {
    State& s = st();
    if (s.reloadPending) return;
    s.reloadPending = true;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        st().reloadPending = false;
        st_widgets_reload();
    });
}

// The covers no longer shown.
void prune() {
    State& s = st();
    std::set<std::string> keep{s.cover};
    for (const Recent& r : s.recents) keep.insert(r.cover);
    NSURL* covers = [s.dir URLByAppendingPathComponent:@"covers" isDirectory:YES];
    for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:covers.path error:nil] ?: @[]) {
        if (keep.count("covers/" + std::string(name.UTF8String))) continue;
        if (s.has && coverName(s.now.coverUrl) == "covers/" + std::string(name.UTF8String)) continue;
        [NSFileManager.defaultManager removeItemAtURL:[covers URLByAppendingPathComponent:name] error:nil];
    }
}

bool validVideoId(const std::string& id) {
    return id.size() == 11 && std::all_of(id.begin(), id.end(), [](unsigned char c) { return std::isalnum(c) || c == '-' || c == '_'; });
}

void pushRecent() {
    State& s = st();
    Recent r{s.now.title, s.now.artist, s.cover,
             validVideoId(s.now.videoId) ? "electra://widget/play?v=" + s.now.videoId : std::string("electra://widget/open")};
    std::erase_if(s.recents, [&](const Recent& o) { return o.title == r.title && o.artist == r.artist; });
    s.recents.insert(s.recents.begin(), std::move(r));
    if (s.recents.size() > kRecents) s.recents.resize(kRecents);
}

void write() {
    State& s = st();
    if (!s.dir) return;
    NSMutableArray* recents = [NSMutableArray array];
    for (const Recent& r : s.recents)
        [recents addObject:@{@"title" : ns(r.title), @"artist" : ns(r.artist), @"cover" : ns(r.cover), @"link" : ns(r.link)}];
    NSDictionary* o = @{
        @"v" : @1,
        @"title" : s.has ? ns(s.now.title) : @"",
        @"artist" : s.has ? ns(s.now.artist) : @"",
        @"playing" : @(s.has && s.now.playing),
        @"position" : @(s.now.positionMs),
        @"positionAt" : @(s.positionAt),
        @"duration" : @(s.now.durationMs),
        @"cover" : s.has ? ns(s.cover) : @"",
        @"link" : @"electra://widget/nowplaying",
        @"recents" : recents,
    };
    NSData* data = [NSJSONSerialization dataWithJSONObject:o options:0 error:nil];
    if (!data || ![data writeToURL:[s.dir URLByAppendingPathComponent:@"state.json"] atomically:YES]) {
        ST_LOG_WARN(kTag, "state.json not written");
        return;
    }
    prune();
    scheduleReload();
}

} // namespace

void update(const NowPlaying& now) {
    if (!folder() || now.title.empty()) return;
    State& s = st();
    const bool same = s.has && s.now.title == now.title && s.now.artist == now.artist;
    if (same) {   // only what the widget shows: the state, the length, a jump (it moves the progress itself)
        const int64_t expected = s.now.positionMs + (s.now.playing ? unixMs() - s.positionAt : 0);
        if (s.now.playing == now.playing && s.now.durationMs == now.durationMs && std::llabs(now.positionMs - expected) < 2000 &&
            s.now.coverUrl == now.coverUrl && s.now.videoId == now.videoId)
            return;
    } else if (s.has) {
        pushRecent();
    }
    s.now = now;
    s.has = true;
    s.positionAt = unixMs();
    const std::string name = now.coverUrl.empty() ? std::string() : coverName(now.coverUrl);
    s.cover = exists(name) ? name : std::string();
    if (!same) ST_LOG_INFO(kTag, "song \"{}\" - {}{}, {} recent", now.title, now.artist, s.cover.empty() ? "" : " (cover saved)", s.recents.size());
    write();
}

void setCover(const std::string& url, const std::string& bytes) {
    if (!folder() || url.empty() || bytes.empty()) return;
    State& s = st();
    const std::string name = coverName(url);
    if (!exists(name)) {
        UIImage* image = [UIImage imageWithData:[NSData dataWithBytes:bytes.data() length:bytes.size()]];
        if (!image || image.size.width <= 0 || image.size.height <= 0) return;
        const CGFloat scale = std::min<CGFloat>(1, kCoverSide / std::max(image.size.width, image.size.height));
        const CGSize size = CGSizeMake(std::round(image.size.width * scale), std::round(image.size.height * scale));
        UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat defaultFormat];
        format.scale = 1;
        format.opaque = YES;
        UIImage* small = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format]
            imageWithActions:^(UIGraphicsImageRendererContext*) { [image drawInRect:CGRectMake(0, 0, size.width, size.height)]; }];
        NSData* jpeg = UIImageJPEGRepresentation(small, 0.82);
        if (!jpeg || ![jpeg writeToURL:[s.dir URLByAppendingPathComponent:ns(name)] atomically:YES]) return;
    }
    if (s.has && s.now.coverUrl == url && s.cover != name) {
        s.cover = name;
        ST_LOG_INFO(kTag, "cover saved for \"{}\"", s.now.title);
        write();
    }
}

void clear() {
    State& s = st();
    if (!s.has || !folder()) return;
    pushRecent();
    s.has = false;
    s.cover.clear();
    write();
}

bool openLink(const std::string& url) {
    NSURL* u = [NSURL URLWithString:ns(url)];
    if (!u || ![u.scheme.lowercaseString isEqualToString:@"electra"] || ![u.host.lowercaseString isEqualToString:@"widget"]) return false;
    const std::string what = u.path.length ? std::string(u.path.UTF8String) : std::string();
    ST_LOG_INFO(kTag, "link {}", what);
    if (what == "/play") {
        std::string v;
        for (NSURLQueryItem* q in [NSURLComponents componentsWithURL:u resolvingAgainstBaseURL:NO].queryItems)
            if ([q.name isEqualToString:@"v"] && q.value) v = q.value.UTF8String;
        if (validVideoId(v)) instance::deliverOpenLink(toWide("https://music.youtube.com/watch?v=" + v));
    } else if (what == "/nowplaying") {
        Dispatcher::post([] {
            AppContext& c = ctx();
            if (c.toggleNowPlaying && c.player && c.player->current()) c.toggleNowPlaying(true);
        });
    }
    return true;   // "/open" and anything else: the app is in front, nothing more
}

} // namespace st::app::widgets
#endif
