// login_app (docs/ipad/PLAN.md P8): app/LoginWindow_ios.mm, the sign-in sheet, against a fake local page inside the iPad
// simulator. The iOS counterpart of tests/login/login_test_linux.cpp, with the same checks:
//   1. the sheet opens the start page (then holds it 6 s: CI takes the simulator's screenshot meanwhile);
//   2. a cookie of another name is not taken;
//   3. the fake sp_dc set by a later page is captured, onDone gets it, the sheet goes away;
//   4. Cancel calls onDone("");
//   5. a whole-jar spec (the YouTube Music history's): cookies over two pages; onDone gets every cookie of the site once
//      SAPISID and SID are both there, not before.
// Never talks to Spotify: SHADETUBE_LOGIN_URL / SHADETUBE_LOGIN_COOKIE_URL point the sheet at a server on 127.0.0.1.
// Prints `login_app: ok` or `login_app: FAILED (<n>)` and exits (0 / 1; 2 = the watchdog).
#import <UIKit/UIKit.h>

#include "app/LoginWindow.h"
#include "app/LoginWindow_ios.h"
#include "core/Dispatcher.h"
#include "core/GlibRunLoop_ios.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <vector>

namespace {

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
namespace sheet = st::app::loginsheet;

constexpr const char* kFakeCookie = "FAKE-sp_dc-for-tests-0123456789";
int g_failures = 0;

void check(bool ok, const std::string& what) {
    std::printf("login_app:   %s %s\n", ok ? "ok  " : "FAIL", what.c_str());
    std::fflush(stdout);
    if (!ok) ++g_failures;
}

// One request per connection (tests/login/login_test_linux.cpp's server), each connection on its own thread:
// WebKit opens spare connections ahead of time and may send nothing on them for many seconds, and a server that
// waited on one of those held every later request back (the sp_dc page arrived 20-30 s late on CI).
struct FakeServer {
    int ls = -1;
    uint16_t port = 0;
    std::atomic<int> logins{0}, sets{0}, yt2{0};
    bool start() {
        ls = socket(AF_INET, SOCK_STREAM, 0);
        sockaddr_in a{};
        a.sin_family = AF_INET;
        a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        socklen_t len = sizeof a;
        if (ls < 0 || bind(ls, reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 || listen(ls, 8) != 0 ||
            getsockname(ls, reinterpret_cast<sockaddr*>(&a), &len) != 0)
            return false;
        port = ntohs(a.sin_port);
        std::thread([this] { loop(); }).detach();
        return true;
    }
    void loop() {
        for (;;) {
            const int s = accept(ls, nullptr, nullptr);
            if (s < 0) return;
            std::thread([this, s] { serve(s); }).detach();
        }
    }
    void serve(int s) {
        {
            int one = 1;
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
            std::string req;
            char buf[4096];
            while (req.find("\r\n\r\n") == std::string::npos) {
                const ssize_t n = recv(s, buf, sizeof buf, 0);
                if (n <= 0) break;
                req.append(buf, static_cast<size_t>(n));
            }
            const size_t sp = req.find(' ');
            const std::string path = sp == std::string::npos ? "" : req.substr(sp + 1, req.find(' ', sp + 1) - sp - 1);
            if (path.empty()) {   // a spare connection closed unused
                close(s);
                return;
            }
            std::printf("login_app: server: %s\n", path.c_str());
            std::fflush(stdout);
            std::string extra, body;
            if (path.rfind("/login", 0) == 0) {
                ++logins;
                body = R"(<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Fake login</title><style>body{font:18px -apple-system,sans-serif;background:#121212;color:#fff;display:flex;
flex-direction:column;align-items:center;justify-content:center;height:90vh;margin:0}.b{background:#1ed760;color:#000;
border-radius:24px;padding:12px 32px;font-weight:bold}</style></head><body><h2>ShadeTube login test</h2>
<p>A local fake page &mdash; not Spotify.</p><p>Türkçe: ğüşiöç ĞÜŞİÖÇ</p><div class="b">Sign in (fake)</div></body></html>)";
            } else if (path == "/other") {
                extra = "Set-Cookie: not_sp_dc=other; Path=/\r\n";
                body = "<html><body>other</body></html>";
            } else if (path == "/yt") {
                extra = "Set-Cookie: PREF=f6=40000000; Path=/\r\nSet-Cookie: SID=fake-sid; Path=/; HttpOnly\r\n";
                body = "<html><body>step 1<script>setTimeout(() => location.href = '/yt2', 400)</script></body></html>";
            } else if (path == "/yt2") {
                ++yt2;
                extra = "Set-Cookie: SAPISID=fake-sapisid/A; Path=/\r\n";
                body = "<html><body>step 2</body></html>";
            } else if (path == "/set") {
                ++sets;
                extra = std::string("Set-Cookie: sp_dc=") + kFakeCookie + "; Path=/; HttpOnly; Max-Age=3600\r\n";
                body = "<html><body>signed in (fake)</body></html>";
            } else {
                body = "<html><body>404</body></html>";
            }
            const std::string resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: " +
                                     std::to_string(body.size()) + "\r\n" + extra + "Connection: close\r\n\r\n" + body;
            (void)send(s, resp.data(), resp.size(), 0);
            close(s);
        }
    }
    std::string url(const char* path) const { return "http://127.0.0.1:" + std::to_string(port) + path; }
};

std::set<std::string> parts(const std::string& jar) {
    std::set<std::string> out;
    for (size_t at = 0; at <= jar.size();) {
        size_t end = jar.find("; ", at);
        if (end == std::string::npos) end = jar.size();
        if (end > at) out.insert(jar.substr(at, end - at));
        at = end + 2;
    }
    return out;
}

// The script: steps that wait for a condition (with a limit) and then act. Run from a 100 ms timer on the main thread,
// so UIKit and WebKit keep running in between (a blocking pump would stall them).
struct Step {
    std::string what;                  // the check's name ("" = no check, a plain wait / action)
    std::function<bool()> until;       // done when true (null: at once)
    std::chrono::milliseconds limit;   // until() must be true by then; the check fails otherwise (and the script goes on)
    std::function<void()> then;        // run after (pass or fail)
    bool expectTimeout = false;        // the check passes when until() stays false for the whole limit
};

FakeServer g_server;
std::vector<Step> g_steps;
size_t g_at = 0;
Clock::time_point g_stepStart;
std::optional<std::string> g_result;

bool startPageShown() { return sheet::isOpen() && g_server.logins > 0 && !sheet::loading() && sheet::pageTitle() == "Fake login"; }

void add(std::string what, std::function<bool()> until, std::chrono::milliseconds limit, std::function<void()> then = {}) {
    g_steps.push_back({std::move(what), std::move(until), limit, std::move(then), false});
}
void addNot(std::string what, std::function<bool()> stays, std::chrono::milliseconds limit) {
    g_steps.push_back({std::move(what), std::move(stays), limit, {}, true});
}
void addPause(std::chrono::milliseconds ms, std::function<void()> then = {}) {
    g_steps.push_back({"", [] { return false; }, ms, std::move(then), true});
}
void addAction(std::function<void()> fn) { g_steps.push_back({"", nullptr, 0ms, std::move(fn), false}); }

void finish() {
    std::printf(g_failures ? "login_app: FAILED (%d)\n" : "login_app: ok\n", g_failures);
    std::fflush(stdout);
    usleep(1500000);   // simctl's console relay is asynchronous
    std::exit(g_failures ? 1 : 0);
}

void tick() {
    if (g_at >= g_steps.size()) {
        finish();
        return;
    }
    Step& s = g_steps[g_at];
    const bool met = !s.until || s.until();
    const bool timedOut = Clock::now() - g_stepStart >= s.limit;
    if (s.expectTimeout) {
        if (met && !s.what.empty()) check(false, s.what);
        if (!met && !timedOut) return;
        if (!met && !s.what.empty()) check(true, s.what);
    } else {
        if (!met && !timedOut) return;
        if (!s.what.empty()) check(met, s.what);
    }
    if (s.then) s.then();
    ++g_at;
    g_stepStart = Clock::now();
}

void openSpotify() {
    g_result.reset();
    st::app::LoginWindow::open(nullptr, L"", [](std::string c) { std::printf("login_app: onDone (%zu bytes)\n", c.size()); std::fflush(stdout); g_result = std::move(c); });
}

void buildScript() {
    std::printf("login_app: sign-in\n");
    addAction(openSpotify);
    add("sheet opened", [] { return sheet::isOpen(); }, 5s);
    add("start page loaded (" + g_server.url("/login") + ")", startPageShown, 20s, [] {
        std::printf("login_app: start page shown, holding\n");   // CI's cue for the simulator screenshot
        std::fflush(stdout);
    });
    addPause(6s);
    add("no result before the cookie", [] { return !g_result.has_value(); }, 0ms, [] { sheet::load(g_server.url("/other")); });
    addNot("another cookie is not taken", [] { return g_result.has_value(); }, 2s);
    addAction([] { sheet::load(g_server.url("/set")); });
    add("onDone called after the cookie was set", [] { return g_result.has_value(); }, 20s);
    add("the fake sp_dc handed back", [] { return g_result && *g_result == kFakeCookie; }, 0ms);
    add("sheet closed", [] { return !sheet::isOpen(); }, 3s);
    addPause(1500ms);   // the dismissal animation

    addAction([] { std::printf("login_app: cancelled by the user\n"); });
    addAction(openSpotify);
    add("sheet opened", [] { return sheet::isOpen(); }, 5s);
    add("start page loaded", startPageShown, 20s, [] { sheet::cancel(); });
    add("onDone called", [] { return g_result.has_value(); }, 5s);
    add("with an empty cookie (a fresh store has none)", [] { return g_result && g_result->empty(); }, 0ms);
    add("sheet closed", [] { return !sheet::isOpen(); }, 3s);
    addPause(1500ms);

    addAction([] {
        std::printf("login_app: whole jar (SAPISID + SID)\n");
        g_result.reset();
        st::app::LoginSpec spec;
        spec.title = L"login_app";
        spec.startUrl = g_server.url("/yt");
        spec.cookieUrl = g_server.url("/");
        spec.required = {"SAPISID", "SID"};
        spec.wholeJar = true;
        spec.logTag = "login_app";
        st::app::LoginWindow::open(nullptr, L"", spec, [](std::string c) { std::printf("login_app: onDone (%zu bytes)\n", c.size()); std::fflush(stdout); g_result = std::move(c); });
    });
    add("onDone called", [] { return g_result.has_value(); }, 20s);
    add("not finished on the first page (SAPISID came with the second)", [] { return g_server.yt2 > 0; }, 0ms);
    add("every cookie of the site, HttpOnly ones too", [] {
        return g_result && parts(*g_result) == std::set<std::string>{"PREF=f6=40000000", "SID=fake-sid", "SAPISID=fake-sapisid/A"};
    }, 0ms);
    add("sheet closed", [] { return !sheet::isOpen(); }, 3s);
}

} // namespace

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property(strong, nonatomic) UIWindow* window;
@end

@implementation AppDelegate
- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
    st::Dispatcher::init();
    st::glibrunloop::install();
    std::thread([] {
        std::this_thread::sleep_for(150s);
        std::printf("login_app: FAILED: watchdog (150 s) at step %zu of %zu\n", g_at, g_steps.size());
        std::fflush(stdout);
        _exit(2);
    }).detach();

    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController* root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor colorWithRed:0.07 green:0.07 blue:0.07 alpha:1];
    self.window.rootViewController = root;
    [self.window makeKeyAndVisible];

    if (!g_server.start()) {
        std::printf("login_app: FAILED: the fake server did not start\n");
        std::fflush(stdout);
        std::exit(1);
    }
    setenv("SHADETUBE_LOGIN_URL", g_server.url("/login").c_str(), 1);
    setenv("SHADETUBE_LOGIN_COOKIE_URL", g_server.url("/").c_str(), 1);
    buildScript();
    g_stepStart = Clock::now();
    // Once the window is on screen (a sheet cannot be presented before).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        g_stepStart = Clock::now();
        [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer*) { tick(); }];
    });
    return YES;
}
@end

int main(int argc, char* argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
