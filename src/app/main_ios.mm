// ShadeTube / Electra entry point on iPadOS (docs/ipad/PLAN.md P6.1): the same startup order as main_linux.cpp, inside
// UIApplicationMain. UIKit owns the main thread's run loop, so there is no g_main_loop_run and no App::run loop: GLib's default
// context is driven from the CFRunLoop (core/GlibRunLoop_ios) and App::run only arms its periodic timers (App.cpp, P6.2).
//
// The classic application delegate (the Info.plist has no scene manifest): one UIWindow whose root view controller is
// STRootViewController (ui/WindowUikit.h), the host view of ui::Window's canvas view. didFinishLaunching does what main_linux.cpp
// does before its window (logging, settings, crash handler, thread pool, Dispatcher, the run loop bridge, device, fonts, theme),
// then makes the window and the App. There is no single instance logic (Instance_ios.cpp) and no quit: the user leaves the app
// through the system; AppLifecycle_ios.mm saves when it goes to the background.
//
// Flags (simctl launch <udid> az.electra.ipad -- <flags>; the environment of the app comes from SIMCTL_CHILD_<NAME>):
//   --screenshot <ms> [file.png]   capture the window after <ms> and end the process (file: default tmp/electra-screenshot.png)
//   --sandbox [dir]                an empty-by-default profile folder in tmp (SHADETUBE_DATA_DIR, which wins when set)
//   --preview --login --play --download --open-link --play-episode --route --mini --command --crash-test --palette --theme
//   --toast-at --theme-at          as on the other platforms (docs/DEVELOPMENT.md 5.3); a bare shadetube: / electra: link opens
// A run that ends itself (a capture) prints its verdict ("electra: screenshot saved ..." / "electra: FAILED: ...") and waits
// 1.5 s before _exit so that `simctl launch --console`'s relay delivers it (tests/ios/ui_gallery/main.mm).
#if defined(ST_IOS) && ST_IOS
#import <UIKit/UIKit.h>

#include "app/App.h"
#include "app/AppContext.h"
#include "app/AppLifecycle_ios.h"
#include "app/Instance.h"
#include "app/ProxySettings.h"
#include "app/ThemeStudio.h"
#include "app/WidgetBridge_ios.h"
#include "app/WinShell.h"
#include "core/CrashHandler.h"
#include "core/Dispatcher.h"
#include "core/GlibRunLoop_ios.h"
#include "core/I18n.h"
#include "core/Log.h"
#include "core/Paths.h"
#include "core/Settings.h"
#include "core/ThreadPool.h"
#include "core/Utf.h"
#include "gfx/Device.h"
#include "gfx/Text.h"
#include "gfx/Theme.h"
#include "ui/Anim.h"
#include "ui/Controls.h"
#include "ui/WindowUikit.h"

#include <algorithm>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <exception>
#include <filesystem>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

namespace {

namespace fs = std::filesystem;

// Dev window box / orientation (devWindow() below).
struct DevWindow {
    float w = 0, h = 0;
    std::string orientation;
};

// Process-lifetime state (never destroyed: the process ends with _exit or is killed by the system).
struct Globals {
    st::app::LaunchOptions options;
    std::unique_ptr<st::ThreadPool> pool;
    std::unique_ptr<st::app::App> app;
    DevWindow devWindow;
    bool testRun = false;   // a capture / a test profile: end the process on a failure instead of waiting for a person
};

Globals& globals() {
    static Globals* g = new Globals;
    return *g;
}

std::optional<st::ThemeMode> themeArg(const std::string& v) {
    if (v == "light") return st::ThemeMode::Light;
    if (v == "dark") return st::ThemeMode::Dark;
    if (v == "system") return st::ThemeMode::System;
    return std::nullopt;
}

// A positional argument: a shadetube: / electra: / spotify: / web link.
bool looksLikeLink(const std::string& a) { return !a.empty() && a[0] != '-' && a.find(':') != std::string::npos; }

std::string tempFile(const char* name) {
    NSString* dir = NSTemporaryDirectory();
    return std::string(dir.UTF8String ? dir.UTF8String : "/tmp/") + (dir.length > 0 && ![dir hasSuffix:@"/"] ? "/" : "") + name;
}

// Arguments as the other platforms' parseArgs reads them (main_linux.cpp), from NSProcessInfo.arguments.
st::app::LaunchOptions parseArgs(const std::vector<std::string>& args) {
    st::app::LaunchOptions o;
    const size_t n = args.size();
    for (size_t i = 1; i < n; ++i) {
        const std::string& a = args[i];
        const bool one = i + 1 < n;
        if (a == "--preview") o.preview = true;
        else if (a == "--login") o.login = true;
        else if (a == "--play" && one) o.previewPlay = args[++i];
        else if (a == "--download" && one) o.download = args[++i];
        else if (a == "--open-link" && one) o.openLink = st::toWide(args[++i]);
        else if (a == "--play-episode" && one) o.playEpisode = args[++i];
        else if (a == "--route" && one) o.route = args[++i];
        else if (a == "--mini") o.mini = true;
        else if (a == "--command" && one) o.command = st::app::winshell::parseCommand(st::toWide(args[++i]));
        else if (a == "--crash-test") o.crashTest = true;
        else if (a == "--palette") o.palette = (one && args[i + 1][0] != '-') ? st::toWide(args[++i]) : std::wstring();
        else if (a == "--theme" && one) {
            if (auto m = themeArg(args[++i])) o.theme = m;
        } else if (a == "--toast-at" && i + 2 < n) {
            o.toastAtMs = std::atoi(args[++i].c_str());
            o.toastText = st::toWide(args[++i]);
        } else if (a == "--theme-at" && i + 2 < n) {
            o.themeSwitchAtMs = std::atoi(args[++i].c_str());
            if (auto m = themeArg(args[++i])) o.themeSwitchTo = *m;
            else o.themeSwitchAtMs = 0;
        } else if (a == "--screenshot" && one) {
            o.screenshotAfterMs = std::atoi(args[++i].c_str());
            // The file is optional on iOS: simctl users have no folder to name; the verdict line says where it went.
            o.screenshotPath = st::toWide(i + 1 < n && args[i + 1][0] != '-' ? args[++i] : tempFile("electra-screenshot.png"));
        } else if (a == "--sandbox") {
            if (one && args[i + 1][0] != '-') ++i;   // its folder: main() already used it
        } else if (looksLikeLink(a) && o.openLink.empty()) {
            o.openLink = st::toWide(a);
        }
    }
    return o;
}

// --sandbox [dir]: a profile folder of its own, before anything asks core/Paths (it reads SHADETUBE_DATA_DIR once).
// SHADETUBE_DATA_DIR from the environment (SIMCTL_CHILD_SHADETUBE_DATA_DIR) wins.
void applySandbox(const std::vector<std::string>& args) {
    for (size_t i = 1; i < args.size(); ++i) {
        if (args[i] != "--sandbox") continue;
        if (const char* v = std::getenv("SHADETUBE_DATA_DIR"); v && *v) return;
        const std::string dir = i + 1 < args.size() && args[i + 1][0] != '-' ? args[i + 1] : tempFile("electra-sandbox");
        setenv("SHADETUBE_DATA_DIR", dir.c_str(), 1);
        return;
    }
}

// Dev (docs/ipad/PLAN.md P9.2): --window-size WxH (points: the app in a box of that size, uikit::setDevHostSize) and
// --orientation landscape|portrait (asks the scene to turn, so CI screenshots landscape iPads).
DevWindow devWindow(const std::vector<std::string>& args) {
    DevWindow d;
    for (size_t i = 1; i + 1 < args.size(); ++i) {
        if (args[i] == "--window-size") {
            float w = 0, h = 0;
            if (std::sscanf(args[i + 1].c_str(), "%fx%f", &w, &h) == 2 && w >= 320 && h >= 320) {
                d.w = w;
                d.h = h;
            }
        } else if (args[i] == "--orientation") {
            d.orientation = args[i + 1];
        }
    }
    return d;
}

// `simctl launch --console` relays the app's output asynchronously: a process that ends at once loses its last lines.
[[noreturn]] void endProcess(int code) {
    std::fflush(stdout);
    std::fflush(stderr);
    usleep(1500000);
    _exit(code);
}

// A fatal error while starting: said on stdout / stderr, in the log, and (on a device) to the person.
void startupFailed(const std::string& what, UIViewController* host) {
    ST_LOG_ERROR("app", "fatal: {}", what);
    std::printf("electra: FAILED: %s\n", what.c_str());
    std::fflush(stdout);
    if (globals().testRun || !host) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            _exit(1);
        });
        return;
    }
    const std::wstring text = st::i18n::format(st::tr(L"ShadeTube beklenmedik bir hata nedeniyle kapanıyor.\n\n{}"), {st::toWide(what)});
    NSString* message = [NSString stringWithUTF8String:st::toUtf8(text).c_str()];
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Electra" message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction*) {
        _exit(1);
    }]];
    [host presentViewController:alert animated:YES completion:nil];
}

// App::onFinished (UI thread, outside App's timer): a capture was taken, or quit() ran.
void appFinished() {
    auto& g = globals();
    if (g.options.screenshotAfterMs > 0) {
        // The dev capture: App wrote the PNG and left the saved state alone. No teardown that could crash after the verdict.
        const std::string path = st::toUtf8(g.options.screenshotPath);
        std::error_code ec;
        const bool ok = fs::exists(path, ec) && fs::file_size(path, ec) > 0;
        std::printf(ok ? "electra: screenshot saved %s\n" : "electra: FAILED: no screenshot at %s\n", path.c_str());
        st::log::shutdown();
        endProcess(ok ? 0 : 1);
    }
    // quit() (a dev switch; the app has no Quit): everything saved and freed as on the other platforms, then the process ends.
    g.app.reset();
    st::app::proxysettings::uninstallNotices();
    st::Dispatcher::shutdown();
    st::log::shutdown();
    endProcess(0);
}

// Everything main_linux.cpp does before the window. Throws on failure.
void startPlatform() {
    auto& g = globals();
    auto& settings = st::Settings::get();
    settings.load();
    st::i18n::init(settings.language);   // UI language is fixed for the process
    st::log::init();
    ST_LOG_INFO("app", "Electra starting (iPadOS {})", [UIDevice.currentDevice.systemVersion UTF8String]);
    if (g.options.crashTest) st::crash::crashForTest();
    st::ui::motion::setReduced(settings.reduceMotion);
    st::ui::setFlatSeek(!settings.seekWave);
    st::app::proxysettings::applySaved();   // the app-wide proxy, before the first request

    g.pool = std::make_unique<st::ThreadPool>(std::clamp(std::thread::hardware_concurrency(), 4u, 8u));
    st::ThreadPool::setShared(g.pool.get());
    st::Dispatcher::init();
    st::app::proxysettings::installNotices();
    st::glibrunloop::install();   // GLib's default context on UIKit's run loop (after Dispatcher::init)
    if (!st::glibrunloop::installed()) throw std::runtime_error("the GLib run loop did not install");

    st::gfx::Device::get().init();
    st::gfx::Fonts::init();
    const st::ThemeMode themeMode = g.options.theme.value_or(settings.theme);
    const bool light = st::app::resolveLightTheme(themeMode);
    ST_LOG_INFO("theme", "{} theme (mode {}{})", light ? "light" : "dark",
                themeMode == st::ThemeMode::System ? "system" : themeMode == st::ThemeMode::Light ? "light" : "dark",
                g.options.theme ? ", --theme" : "");
    st::app::themes::startup(light);
}

// The App, once the root view controller's view is the host view. Throws on failure.
void startApp() {
    auto& g = globals();
    g.app = std::make_unique<st::app::App>(g.options);
    g.app->onFinished = [] { appFinished(); };
    g.app->run();   // arms the periodic timers and returns
    if (g.options.screenshotAfterMs > 0) {
        std::printf("electra: screenshot after %d ms to %s\n", g.options.screenshotAfterMs, st::toUtf8(g.options.screenshotPath).c_str());
        std::fflush(stdout);
        // The watchdog: a capture that never happens must not leave a test hanging.
        const int ms = g.options.screenshotAfterMs;
        std::thread([ms] {
            std::this_thread::sleep_for(std::chrono::milliseconds(ms) + std::chrono::seconds(90));
            std::printf("electra: FAILED: timeout waiting for the screenshot\n");
            endProcess(2);
        }).detach();
    }
}

} // namespace

@interface ElectraAppDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow* window;
@end

@implementation ElectraAppDelegate

- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
    (void)application;
    (void)launchOptions;
    try {
        startPlatform();
    } catch (const std::exception& e) {
        startupFailed(e.what(), nil);
        return YES;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
#pragma clang diagnostic pop
    const DevWindow dev = globals().devWindow;
    if (dev.w > 0) st::ui::uikit::setDevHostSize(dev.w, dev.h);
    STRootViewController* root = [[STRootViewController alloc] init];
    self.window.rootViewController = root;
    [self.window makeKeyAndVisible];
    if (dev.orientation == "landscape" || dev.orientation == "portrait") {
        const bool land = dev.orientation == "landscape";
        UIWindowSceneGeometryPreferencesIOS* prefs = [[UIWindowSceneGeometryPreferencesIOS alloc]
            initWithInterfaceOrientations:land ? UIInterfaceOrientationMaskLandscapeRight : UIInterfaceOrientationMaskPortrait];
        [self.window.windowScene requestGeometryUpdateWithPreferences:prefs
                                          errorHandler:^(NSError* error) {
                                              ST_LOG_WARN("app", "dev: orientation not changed: {}",
                                                          error.localizedDescription.UTF8String ?: "?");
                                          }];
        ST_LOG_INFO("app", "dev: asked for {} orientation", dev.orientation);
    }
    [root loadViewIfNeeded];   // viewDidLoad: uikit::setHostView(root.view), where ui::Window's canvas views go
    try {
        startApp();
    } catch (const std::exception& e) {
        startupFailed(e.what(), root);
    }
    return YES;
}

// An electra: / shadetube: / Spotify / YouTube link (Info.plist CFBundleURLTypes): the handler App gave Instance (it is queued
// while App does not exist yet). A file of the Files app (LSSupportsOpeningDocumentsInPlace) arrives as a file URL too.
- (BOOL)application:(UIApplication*)app openURL:(NSURL*)url options:(NSDictionary<UIApplicationOpenURLOptionsKey, id>*)options {
    (void)app;
    (void)options;
    NSString* text = url.isFileURL ? url.path : url.absoluteString;
    if (text.length == 0) return NO;
    try {
        if (!url.isFileURL && st::app::widgets::openLink(text.UTF8String)) return YES;   // a Home Screen widget's tap
        st::app::instance::deliverOpenLink(st::toWide(std::string(text.UTF8String)));
    } catch (const std::exception& e) {
        ST_LOG_ERROR("app", "open url: {}", e.what());
        return NO;
    }
    return YES;
}

- (void)applicationDidEnterBackground:(UIApplication*)application {
    (void)application;
    st::app::ioslife::didEnterBackground(globals().app.get());
}

- (void)applicationWillEnterForeground:(UIApplication*)application {
    (void)application;
    st::app::ioslife::willEnterForeground(globals().app.get());
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication*)application {
    (void)application;
    st::app::ioslife::didReceiveMemoryWarning(globals().app.get());
}

- (void)applicationWillTerminate:(UIApplication*)application {
    (void)application;
    st::app::ioslife::willTerminate(globals().app.get());
}

@end

int main(int argc, char* argv[]) {
    @autoreleasepool {
        std::setvbuf(stdout, nullptr, _IONBF, 0);   // the console relay sees every line
        // A socket a peer closed must fail a send, not end the process.
        std::signal(SIGPIPE, SIG_IGN);
        std::vector<std::string> args;
        for (NSString* a in NSProcessInfo.processInfo.arguments) args.emplace_back(a.UTF8String ? a.UTF8String : "");
        if (args.empty()) args.emplace_back(argc > 0 ? argv[0] : "Electra");
        applySandbox(args);
        st::crash::install();
        auto& g = globals();
        g.options = parseArgs(args);
        g.devWindow = devWindow(args);
        const char* data = std::getenv("SHADETUBE_DATA_DIR");
        g.testRun = g.options.screenshotAfterMs > 0 || (data && *data);
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([ElectraAppDelegate class]));
    }
}

#endif   // ST_IOS
