// LoginWindow on iPadOS (see LoginWindow.h; docs/ipad/PLAN.md P8.1): LoginWindow_mac.mm's flow in a sheet. A
// UINavigationController (the spec's title, a Cancel button) with a WKWebView is presented as a form sheet over the
// topmost view controller. Each sign-in gets a non-persistent WKWebsiteDataStore, so a second account starts with an empty
// cookie jar (`userDataDir` is not needed: nothing is kept). After every finished load and every cookie change the cookie
// store is read; the cookies the browser would send to spec.cookieUrl (domain, path, Secure) go through loginCookies(), and
// a non-empty answer ends the sign-in. Cancel, a swipe down or a failure to present report "". Cookie values are never
// logged.
//
// Spotify's "Continue with Google / Apple / Facebook" open pop-ups; they load in the same view (Google may refuse an
// embedded browser: the e-mail and password form and "Çerezle giriş yap" stay the ways in).
//
// Dev / tests: the spec's environment variables (SHADETUBE_LOGIN_URL / SHADETUBE_LOGIN_COOKIE_URL for Spotify,
// SHADETUBE_YTM_LOGIN_URL / ..._COOKIE_URL for the YouTube Music history) replace its URLs; app/LoginWindow_ios.h has the
// hooks tests/ios/login_app drives the sheet with.
// TODO: the app-wide proxy (core/Proxy) -> WKWebsiteDataStore.proxyConfigurations (iOS 17).
#if defined(ST_IOS) && ST_IOS
#include "app/LoginWindow.h"
#include "app/LoginWindow_ios.h"

#include "core/Dispatcher.h"
#include "core/I18n.h"
#include "core/Log.h"
#include "core/Utf.h"

#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

#include <cstdio>
#include <cstdlib>
#include <string>
#include <utility>
#include <vector>

// tests/ios/login_app: each step of a finish on the console (the app's log is not there).
#ifdef ST_LOGIN_TRACE
#define TRACE(...) (std::fprintf(stdout, "login trace: " __VA_ARGS__), std::fputc('\n', stdout), std::fflush(stdout))
#else
#define TRACE(...) ((void)0)
#endif

namespace {

constexpr const char* kStartUrl = "https://accounts.spotify.com/en/login?continue=https%3A%2F%2Fopen.spotify.com%2F";
constexpr const char* kCookieUrl = "https://open.spotify.com";

st::app::LoginSpec spotifySpec() {
    st::app::LoginSpec s;
    s.title = st::tr(L"Spotify ile bağlan");
    s.startUrl = kStartUrl;
    s.cookieUrl = kCookieUrl;
    s.required = {"sp_dc"};
    s.logTag = "spotify";
    s.startUrlEnv = "SHADETUBE_LOGIN_URL";
    s.cookieUrlEnv = "SHADETUBE_LOGIN_COOKIE_URL";
    return s;
}

std::string envOr(const std::string& name, const std::string& fallback) {
    const char* v = name.empty() ? nullptr : std::getenv(name.c_str());
    return v && *v ? std::string(v) : fallback;
}

NSString* ns(const std::string& s) { return [NSString stringWithUTF8String:s.c_str()] ?: @""; }

// The window scene the user works in, and its topmost presented view controller (as SystemOpen_ios.mm).
UIViewController* topViewController() {
    UIWindowScene* chosen = nil;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene* ws = static_cast<UIWindowScene*>(scene);
        if (ws.activationState == UISceneActivationStateForegroundActive) {
            chosen = ws;
            break;
        }
        if (!chosen) chosen = ws;
    }
    if (!chosen) return nil;
    UIWindow* window = chosen.keyWindow ?: chosen.windows.firstObject;
    UIViewController* vc = window.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    return vc;
}

// A cookie the browser would send to `url`: its domain is the host or a parent of it (a host-only cookie: the host
// itself), its path a prefix of the URL's, and a Secure one only over https.
bool sentTo(NSHTTPCookie* c, NSURL* url) {
    NSString* host = url.host.lowercaseString ?: @"";
    NSString* domain = c.domain.lowercaseString ?: @"";
    if ([domain hasPrefix:@"."]) domain = [domain substringFromIndex:1];
    if (![host isEqualToString:domain] && ![host hasSuffix:[@"." stringByAppendingString:domain]]) return false;
    NSString* path = url.path.length ? url.path : @"/";
    NSString* cpath = c.path.length ? c.path : @"/";
    if (![path hasPrefix:cpath]) return false;
    if (c.isSecure && ![url.scheme.lowercaseString isEqualToString:@"https"]) return false;
    return true;
}

} // namespace

@class STLoginSheet;
static __weak STLoginSheet* g_current = nil;   // the sheet on screen (test hooks)

@interface STLoginSheet : UIViewController <WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver,
                                            UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithSpec:(st::app::LoginSpec)spec done:(std::function<void(std::string)>)onDone;
- (BOOL)presentSheet;
- (void)cancel;
- (WKWebView*)webView;
- (BOOL)finished;
@end

@implementation STLoginSheet {
    st::app::LoginSpec _spec;
    std::function<void(std::string)> _onDone;
    UINavigationController* _nav;
    WKWebView* _view;
    WKHTTPCookieStore* _cookies;
    NSURL* _cookieUrl;
    std::string _result;
    BOOL _finished;
    STLoginSheet* _selfRef;   // keeps the sheet alive while it is presented
    NSTimer* _poll;           // reads the jar every second while the sheet is up
}

- (instancetype)initWithSpec:(st::app::LoginSpec)spec done:(std::function<void(std::string)>)onDone {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _spec = std::move(spec);
        _onDone = std::move(onDone);
        _spec.startUrl = envOr(_spec.startUrlEnv, _spec.startUrl);
        _spec.cookieUrl = envOr(_spec.cookieUrlEnv, _spec.cookieUrl);
        _cookieUrl = [NSURL URLWithString:ns(_spec.cookieUrl)];
    }
    return self;
}

- (WKWebView*)webView { return _view; }
- (BOOL)finished { return _finished; }

- (void)loadView {
    WKWebViewConfiguration* config = [[WKWebViewConfiguration alloc] init];
    config.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    _cookies = config.websiteDataStore.httpCookieStore;
    [_cookies addObserver:self];
    _view = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    _view.navigationDelegate = self;
    _view.UIDelegate = self;
    self.view = _view;
}

- (BOOL)presentSheet {
    UIViewController* top = topViewController();
    NSURL* start = [NSURL URLWithString:ns(_spec.startUrl)];
    if (!top || !start || !_cookieUrl) {
        ST_LOG_WARN(_spec.logTag, "login: no view controller to present the sign-in on, or a bad URL");
        return NO;
    }
    _selfRef = self;
    g_current = self;
    self.title = ns(st::toUtf8(_spec.title));
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                          target:self
                                                                                          action:@selector(cancel)];
    _nav = [[UINavigationController alloc] initWithRootViewController:self];
    _nav.modalPresentationStyle = UIModalPresentationFormSheet;
    _nav.preferredContentSize = CGSizeMake(540, 760);
    _nav.presentationController.delegate = self;   // a swipe down is a cancel
    (void)self.view;                               // the web view and the cookie observer exist from here on
    [_view loadRequest:[NSURLRequest requestWithURL:start]];
    [top presentViewController:_nav animated:YES completion:nil];
    // WebKit's cookie observer can be late or miss a change (a cookie stored just after the page finished, a busy
    // device): the jar is also read once a second until the sign-in ends.
    __weak STLoginSheet* weakSelf = self;
    _poll = [NSTimer scheduledTimerWithTimeInterval:1.0
                                            repeats:YES
                                              block:^(NSTimer*) { [weakSelf checkCookies]; }];
    ST_LOG_INFO(_spec.logTag, "login: sign-in sheet shown");
    return YES;
}

- (void)checkCookies {
    if (_finished) return;
    [_cookies getAllCookies:^(NSArray<NSHTTPCookie*>* all) {
        if (self->_finished) return;
        std::vector<std::pair<std::string, std::string>> jar;
        for (NSHTTPCookie* c in all)
            if (sentTo(c, self->_cookieUrl)) jar.emplace_back(c.name.UTF8String ?: "", c.value.UTF8String ?: "");
        std::string answer = st::app::loginCookies(self->_spec, jar);
        if (answer.empty()) return;
        self->_result = std::move(answer);
        ST_LOG_INFO(self->_spec.logTag, "login: cookies captured");
        [self finishDismissing:YES];
    }];
}

- (void)cancel {
    if (_finished) return;
    ST_LOG_INFO(_spec.logTag, "login: cancelled");
    [self finishDismissing:YES];
}

// `dismiss`: the sheet is still up (a swipe already took it away otherwise).
- (void)finishDismissing:(BOOL)dismiss {
    if (_finished) return;
    _finished = YES;
    TRACE("finish (dismiss %d, result %s)", dismiss ? 1 : 0, _result.empty() ? "empty" : "set");
    // Leave the WebKit callback first (LoginWindow_mac.mm does the same).
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_poll invalidate];
        self->_poll = nil;
        [self->_cookies removeObserver:self];
        self->_view.navigationDelegate = nil;
        self->_view.UIDelegate = nil;
        [self->_view stopLoading];
        TRACE("finish: on the main queue, presenting %p", (__bridge void*)self->_nav.presentingViewController);
        auto cb = std::move(self->_onDone);
        std::string result = std::move(self->_result);
        auto report = [cb = std::move(cb), result = std::move(result)]() mutable {
            TRACE("finish: report (callback %d)", cb ? 1 : 0);
            if (cb) st::Dispatcher::post([cb = std::move(cb), result = std::move(result)]() mutable { cb(std::move(result)); });
        };
        if (dismiss && self->_nav.presentingViewController) {
            __block auto pending = std::move(report);
            [self->_nav.presentingViewController dismissViewControllerAnimated:YES
                                                                    completion:^{
                                                                        TRACE("finish: dismissed");
                                                                        pending();
                                                                    }];
        } else {
            report();
        }
        if (g_current == self) g_current = nil;
        self->_selfRef = nil;
    });
}

// WKNavigationDelegate
- (void)webView:(WKWebView*)webView didFinishNavigation:(WKNavigation*)navigation { [self checkCookies]; }

- (void)webView:(WKWebView*)webView didFailProvisionalNavigation:(WKNavigation*)navigation withError:(NSError*)error {
    ST_LOG_INFO(_spec.logTag, "login: a page did not load: {}", error.localizedDescription.UTF8String ?: "?");
}

// WKUIDelegate: pop-ups load in the same view.
- (WKWebView*)webView:(WKWebView*)webView
    createWebViewWithConfiguration:(WKWebViewConfiguration*)configuration
               forNavigationAction:(WKNavigationAction*)navigationAction
                    windowFeatures:(WKWindowFeatures*)windowFeatures {
    if (navigationAction.request.URL) [webView loadRequest:navigationAction.request];
    return nil;
}

// WKHTTPCookieStoreObserver
- (void)cookiesDidChangeInCookieStore:(WKHTTPCookieStore*)cookieStore { [self checkCookies]; }

// UIAdaptivePresentationControllerDelegate: swiped down without signing in.
- (void)presentationControllerDidDismiss:(UIPresentationController*)presentationController {
    if (_finished) return;
    ST_LOG_INFO(_spec.logTag, "login: sheet dismissed");
    [self finishDismissing:NO];
}

@end

namespace st::app {

void LoginWindow::open(void* parent, std::wstring userDataDir, std::function<void(std::string)> onDone) {
    open(parent, std::move(userDataDir), spotifySpec(), std::move(onDone));
}

void LoginWindow::open(void* /*parent*/, std::wstring /*userDataDir*/, LoginSpec spec, std::function<void(std::string)> onDone) {
    const std::string tag = spec.logTag;
    STLoginSheet* sheet = [[STLoginSheet alloc] initWithSpec:std::move(spec) done:onDone];
    if ([sheet presentSheet]) return;
    ST_LOG_INFO(tag, "login: the sign-in sheet could not be shown");
    if (onDone) Dispatcher::post([onDone = std::move(onDone)]() mutable { onDone(std::string{}); });
}

namespace loginsheet {

bool isOpen() {
    STLoginSheet* s = g_current;
    return s && !s.finished;
}

bool loading() {
    STLoginSheet* s = g_current;
    return s && s.webView.loading;
}

std::string pageTitle() {
    STLoginSheet* s = g_current;
    NSString* t = s.webView.title;
    return t ? std::string(t.UTF8String) : std::string();
}

void load(const std::string& url) {
    STLoginSheet* s = g_current;
    NSURL* u = [NSURL URLWithString:ns(url)];
    if (s && u) [s.webView loadRequest:[NSURLRequest requestWithURL:u]];
}

void cancel() {
    STLoginSheet* s = g_current;
    [s cancel];
}

} // namespace loginsheet

} // namespace st::app
#endif
