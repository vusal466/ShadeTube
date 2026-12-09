// iPadOS side of app/SystemOpen.h:
//   url()     UIApplication openURL: (Safari for web pages, Mail for mailto:, the system's Settings for app-settings:).
//   path()    a link: as url(); a folder: folder(); a file: the share sheet (UIActivityViewController: Save to Files,
//             AirDrop, Open in another app...), presented over the topmost view controller of the active scene.
//   folder()  the Files app at the folder when it is inside the app's Documents folder (shareddocuments:// URL; the folder is
//             listed there because Info.plist sets UIFileSharingEnabled); anywhere else Files cannot show it and nothing opens
//             (logged).
//   reveal()  the file's folder in Files when the file is inside Documents (which is where "Dışa aktar" / downloads write),
//             else the share sheet.
//   share()   the share sheet for a file (P10.1): exports, share cards and the year in review's cards go on from there, as
//             there is no save dialog (ui/FileDialog writes them to Documents/Exports). savedFile(): that sheet at once, and
//             a toast whose "Paylaş" opens it again. canReveal(): Files can show the file's folder (inside Documents).
// TODO: a QLPreviewController for audio / image / text files ("open") instead of the share sheet.
// UI thread (a call from another thread is hopped to the main queue). Never throws; failures are logged.
#if defined(ST_IOS) && ST_IOS
#include "app/SystemOpen.h"

#include "app/AppContext.h"
#include "core/I18n.h"
#include "core/Log.h"
#include "core/Utf.h"
#include "ui/Popups.h"

#import <UIKit/UIKit.h>

#include <strings.h>

#include <cctype>
#include <string>

namespace st::app::sysopen {
namespace {

constexpr const char* kTag = "open";

NSString* ns(const std::string& s) { return [NSString stringWithUTF8String:s.c_str()] ?: @""; }

void onMain(void (^block)(void)) {
    if ([NSThread isMainThread]) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

// "https:", "mailto:", "app-settings:" (two or more scheme characters: "C:" is a drive, not a link).
bool hasScheme(const std::string& s) {
    size_t i = 0;
    if (s.empty() || !std::isalpha(static_cast<unsigned char>(s[0]))) return false;
    while (i < s.size() && (std::isalnum(static_cast<unsigned char>(s[i])) || s[i] == '+' || s[i] == '-' || s[i] == '.')) ++i;
    return i >= 2 && i < s.size() && s[i] == ':';
}

// The window scene the user works in, and its topmost presented view controller.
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
    UIWindow* window = chosen.keyWindow;
    if (!window) window = chosen.windows.firstObject;
    UIViewController* vc = window.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    return vc;
}

void openUrl(const std::string& uri) {
    if (uri.empty()) return;
    // Windows' Settings pages (ms-settings:sound...) have no counterpart: dropped instead of reaching an unknown-scheme error.
    if (uri.size() >= 12 && strncasecmp(uri.c_str(), "ms-settings:", 12) == 0) {
        ST_LOG_INFO(kTag, "{} not opened (a Windows settings page)", uri);
        return;
    }
    NSURL* url = [NSURL URLWithString:ns(uri)];
    if (!url) {
        ST_LOG_WARN(kTag, "not a URL: {}", uri);
        return;
    }
    const std::string copy = uri;   // the blocks outlive this call (a block copies a C++ object, not a reference to it, but be explicit)
    onMain(^{
        [UIApplication.sharedApplication openURL:url
                                         options:@{}
                               completionHandler:^(BOOL ok) {
                                   if (ok) ST_LOG_INFO(kTag, "opened {}", copy);
                                   else ST_LOG_WARN(kTag, "opening a URL failed: {}", copy);
                               }];
    });
}

// The app's Documents folder, symlinks resolved (/var is /private/var).
NSString* documentsPath() {
    NSArray<NSString*>* dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return dirs.firstObject ? [dirs.firstObject stringByResolvingSymlinksInPath] : nil;
}

bool insideDocuments(NSString* resolved) {
    NSString* docs = documentsPath();
    if (!docs || !resolved) return false;
    return [resolved isEqualToString:docs] || [resolved hasPrefix:[docs stringByAppendingString:@"/"]];
}

// The Files app at a folder of the app's Documents; false when the folder is somewhere Files cannot list.
bool showInFiles(NSString* folder) {
    NSString* resolved = [folder stringByResolvingSymlinksInPath];
    if (!insideDocuments(resolved)) return false;
    NSString* encoded = [resolved stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
    NSURL* url = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:encoded ?: @""]];
    if (!url) return false;
    onMain(^{
        [UIApplication.sharedApplication openURL:url
                                         options:@{}
                               completionHandler:^(BOOL ok) {
                                   if (!ok) ST_LOG_WARN(kTag, "the Files app did not open {}", resolved.UTF8String);
                               }];
    });
    return true;
}

// The share sheet for a file; an iPad needs its popover anchored (the middle of the view, no arrow).
void shareFile(NSString* file) {
    NSURL* url = [NSURL fileURLWithPath:file];
    onMain(^{
        UIViewController* top = topViewController();
        if (!top) {
            ST_LOG_WARN(kTag, "no window to present the share sheet from");
            return;
        }
        UIActivityViewController* sheet = [[UIActivityViewController alloc] initWithActivityItems:@[ url ] applicationActivities:nil];
        if (UIPopoverPresentationController* pop = sheet.popoverPresentationController) {
            pop.sourceView = top.view;
            pop.sourceRect = CGRectMake(CGRectGetMidX(top.view.bounds), CGRectGetMidY(top.view.bounds), 1, 1);
            pop.permittedArrowDirections = 0;
        }
        NSString* name = file.lastPathComponent;
        [top presentViewController:sheet
                          animated:YES
                        completion:^{
                            ST_LOG_INFO(kTag, "share sheet shown for {}", name.UTF8String ?: "");
                        }];
    });
}

bool isDirectory(NSString* path, bool* exists) {
    BOOL dir = NO;
    const BOOL e = [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&dir];
    if (exists) *exists = e;
    return e && dir;
}

void openFolder(const std::string& dir) {
    if (dir.empty()) return;
    if (!showInFiles(ns(dir))) ST_LOG_INFO(kTag, "a folder outside the app's Documents is not shown (the Files app cannot list it): {}", dir);
}

void openFile(const std::string& p) {
    if (p.empty()) return;
    // ShellExecuteW opens a URL handed to path() too (pages pass links through openPath): the same here.
    if (p.front() != '/' && hasScheme(p)) {
        openUrl(p);
        return;
    }
    NSString* path = ns(p);
    bool exists = false;
    if (isDirectory(path, &exists)) {
        openFolder(p);
        return;
    }
    if (!exists) {
        ST_LOG_WARN(kTag, "no such file: {}", p);
        return;
    }
    shareFile(path);
}

void revealFile(const std::string& p) {
    if (p.empty()) return;
    NSString* path = ns(p);
    bool exists = false;
    const bool dir = isDirectory(path, &exists);
    if (!exists) {
        ST_LOG_WARN(kTag, "no such file: {}", p);
        return;
    }
    if (dir) {
        openFolder(p);
        return;
    }
    if (!showInFiles([path stringByDeletingLastPathComponent])) shareFile(path);
}

void shareExisting(const std::string& p) {
    if (p.empty()) return;
    NSString* path = ns(p);
    bool exists = false;
    if (isDirectory(path, &exists) || !exists) {
        ST_LOG_WARN(kTag, "nothing to share at {}", p);
        return;
    }
    shareFile(path);
}

} // namespace

void share(std::wstring_view file) { shareExisting(toUtf8(file)); }

void savedFile(const std::wstring& message, std::wstring_view file) {
    const std::wstring copy(file);
    shareExisting(toUtf8(copy));
    ui::Toasts::show(ctx().window, message, ui::ToastKind::Success, tr(L"Paylaş"), [copy] { shareExisting(toUtf8(copy)); });
}

bool canReveal(std::wstring_view file) {
    if (file.empty()) return false;
    NSString* path = ns(toUtf8(file));
    bool exists = false;
    const bool dir = isDirectory(path, &exists);
    NSString* folder = dir ? path : [path stringByDeletingLastPathComponent];
    return insideDocuments([folder stringByResolvingSymlinksInPath]);
}

void url(std::wstring_view uri) { openUrl(toUtf8(uri)); }
void url(std::string_view uri) { openUrl(std::string(uri)); }
void path(std::wstring_view file) { openFile(toUtf8(file)); }
void folder(std::wstring_view dir) { openFolder(toUtf8(dir)); }
void reveal(std::wstring_view file) { revealFile(toUtf8(file)); }

} // namespace st::app::sysopen
#endif
