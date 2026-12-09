// The file dialogs on iPadOS (ui/FileDialog.h): UIDocumentPickerViewController presented over the topmost view controller
// of the active window scene, waited for in a nested run loop so the call stays synchronous like the desktop's modal
// dialogs (GLib is bridged to the same run loop, so timers, the frame loop and the player keep running meanwhile). UI
// thread only; never throws.
//
// open   Opens the picker with UTTypes made from the filters' patterns ("*.mp3" -> the type of the extension; "*" / "*.*"
//        -> any item; audio + image when no filter gives one). asCopy:YES: the picked files are copied into the app's
//        temporary Inbox, so the returned paths are ordinary readable paths (valid until iOS clears the temporary
//        folder: the caller copies what it keeps). `multiple` -> allowsMultipleSelection.
// folder UTTypeFolder, asCopy:NO. The picked folder's security scope is opened (startAccessingSecurityScopedResource) and
//        kept open for the life of the process, and a bookmark of it is saved in NSUserDefaults (key
//        "az.electra.folderBookmarks": an array of { path, bookmark }) for the next launch:
//            std::vector<std::pair<std::filesystem::path, std::filesystem::path>>
//                st::ui::filedialog::restoreFolderAccess();
//        (defined below, deliberately not declared in FileDialog.h: the app declares it itself where it calls it, once at
//        launch: app/LocalFolders_ios.mm) resolves the saved bookmarks, opens their scopes again and returns the folders
//        that are still reachable as { the path saved with the bookmark, the path it resolves to now } (they differ when
//        the folder or the app's container moved).
// save   LIMITATION: the desktop contract returns a path the caller writes to afterwards. The iOS document picker can only
//        export a file that already exists, so there is no way to let the user pick a destination for a file that does
//        not exist yet. The call therefore returns "<app Documents>/Exports/<fileName>" (the folder is created; the default
//        extension is added when the name has none) without showing anything and an existing file of that name is
//        replaced by the caller's write. The Files app lists the folder (On My iPad > Electra) when Info.plist has
//        UIFileSharingEnabled and LSSupportsOpeningDocumentsInPlace (the app's Info.plist sets them). `folder`, `title`,
//        `acceptLabel` and `filters` are ignored.
// Cancelled (or no way to show the picker) -> an empty path / list.
#include "ui/FileDialog.h"

#if defined(ST_IOS) && ST_IOS
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "core/Log.h"
#include "core/Utf.h"
#include "ui/Window.h"

#include <algorithm>
#include <cctype>
#include <exception>
#include <string>
#include <utility>
#include <vector>

@interface STFileDialogDelegate : NSObject <UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>
@property(nonatomic) BOOL finished;
@property(nonatomic, strong) NSArray<NSURL*>* urls;
@end

@implementation STFileDialogDelegate
- (void)documentPicker:(UIDocumentPickerViewController*)controller didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    self.urls = urls;
    self.finished = YES;
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
    self.finished = YES;
}
// Dismissed by swiping the sheet down.
- (void)presentationControllerDidDismiss:(UIPresentationController*)presentationController {
    self.finished = YES;
}
@end

namespace st::ui::filedialog {

namespace {

NSString* const kBookmarksKey = @"az.electra.folderBookmarks";

NSString* nsFromWide(const std::wstring& w) {
    const std::string u = toUtf8(w);
    return [[NSString alloc] initWithBytes:u.data() length:u.size() encoding:NSUTF8StringEncoding];
}

std::filesystem::path pathFromURL(NSURL* url) {
    const char* p = url.path.UTF8String;
    return p ? std::filesystem::path(std::string(p)) : std::filesystem::path();
}

// The scope-open folder URLs of this process (kept for the process's life: the app reads them whenever it likes).
NSMutableSet<NSURL*>* openFolders() {
    static NSMutableSet<NSURL*>* set = [NSMutableSet set];
    return set;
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
    if (!window) {
        for (UIWindow* w in chosen.windows) {
            if (w.isKeyWindow) {
                window = w;
                break;
            }
        }
    }
    if (!window) window = chosen.windows.firstObject;
    UIViewController* vc = window.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    return vc;
}

// The UTTypes of the filters' patterns.
NSArray<UTType*>* typesFor(const Options& o) {
    NSMutableArray<UTType*>* types = [NSMutableArray array];
    auto add = [&](UTType* t) {
        if (t && ![types containsObject:t]) [types addObject:t];
    };
    for (const Filter& f : o.filters) {
        for (const std::wstring& pat : f.patterns) {
            std::string p = toUtf8(pat);
            if (p == "*" || p == "*.*") {
                add(UTTypeItem);
                continue;
            }
            if (p.rfind("*.", 0) != 0 || p.size() <= 2) continue;
            std::string ext = p.substr(2);
            if (ext.find_first_of("*?[]/") != std::string::npos) continue;
            std::transform(ext.begin(), ext.end(), ext.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
            add([UTType typeWithFilenameExtension:[NSString stringWithUTF8String:ext.c_str()]]);
        }
    }
    if (types.count == 0) {
        add(UTTypeAudio);
        add(UTTypeImage);
    }
    return types;
}

// Presents `picker` and waits for the delegate. nil on cancel / failure, else the picked URLs.
NSArray<NSURL*>* runPicker(UIDocumentPickerViewController* picker, const Options& o) {
    static bool busy = false;
    if (busy) {
        ST_LOG_WARN("ui", "file dialog: one is already open");
        return nil;
    }
    if (![NSThread isMainThread]) {
        ST_LOG_ERROR("ui", "file dialog: called off the main thread");
        return nil;
    }
    UIViewController* top = topViewController();
    if (!top) {
        ST_LOG_ERROR("ui", "file dialog: no view controller to present from");
        return nil;
    }
    STFileDialogDelegate* delegate = [[STFileDialogDelegate alloc] init];
    picker.delegate = delegate;
    if (NSString* title = nsFromWide(o.title); title.length) picker.title = title;
    picker.shouldShowFileExtensions = YES;
    if (!o.folder.empty()) {
        NSString* dir = [NSString stringWithUTF8String:o.folder.string().c_str()];
        if (dir.length && [NSFileManager.defaultManager fileExistsAtPath:dir])
            picker.directoryURL = [NSURL fileURLWithPath:dir isDirectory:YES];
    }
    busy = true;
    [top presentViewController:picker animated:YES completion:nil];
    picker.presentationController.delegate = delegate;

    const CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    CFAbsoluteTime goneSince = 0;
    bool shown = false;
    while (!delegate.finished) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
        const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (picker.presentingViewController) {
            shown = true;
            goneSince = 0;
        } else if (shown) {
            // Dismissed without a delegate call (yet): give the callback a moment, then treat it as cancelled.
            if (goneSince == 0) goneSince = now;
            else if (now - goneSince > 1.0) break;
        } else if (now - start > 5.0) {
            ST_LOG_ERROR("ui", "file dialog: the picker was not presented");
            break;
        }
    }
    busy = false;
    return delegate.finished ? delegate.urls : nil;
}

void storeBookmark(NSURL* url) {
    NSError* err = nil;
    NSData* bm = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:&err];
    if (!bm) {
        ST_LOG_WARN("ui", "folder bookmark failed: {}", err ? err.localizedDescription.UTF8String : "?");
        return;
    }
    NSUserDefaults* ud = NSUserDefaults.standardUserDefaults;
    NSMutableArray* list = [NSMutableArray array];
    for (id e in [ud arrayForKey:kBookmarksKey] ?: @[]) {
        if ([e isKindOfClass:[NSDictionary class]] && ![((NSDictionary*)e)[@"path"] isEqual:url.path]) [list addObject:e];
    }
    [list addObject:@{@"path": url.path ?: @"", @"bookmark": bm}];
    [ud setObject:list forKey:kBookmarksKey];
}

} // namespace

std::filesystem::path save(Window* owner, const Options& options) {
    (void)owner;
    try {
        std::string name = toUtf8(options.fileName);
        if (const size_t slash = name.find_last_of("/\\"); slash != std::string::npos) name = name.substr(slash + 1);
        if (name.empty() || name == "." || name == "..") name = "Export";
        std::string ext = toUtf8(options.defaultExtension);
        while (!ext.empty() && ext.front() == '.') ext.erase(ext.begin());
        if (!ext.empty() && !std::filesystem::path(name).has_extension()) name += "." + ext;

        NSArray<NSString*>* docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        if (docs.count == 0) return {};
        NSString* dir = [docs.firstObject stringByAppendingPathComponent:@"Exports"];
        NSError* err = nil;
        if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&err]) {
            ST_LOG_ERROR("ui", "cannot create the Exports folder: {}", err ? err.localizedDescription.UTF8String : "?");
            return {};
        }
        return std::filesystem::path(std::string(dir.UTF8String)) / name;
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "save dialog failed: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("ui", "save dialog failed");
    }
    return {};
}

std::vector<std::filesystem::path> open(Window* owner, const Options& options, bool multiple) {
    (void)owner;
    std::vector<std::filesystem::path> out;
    try {
        UIDocumentPickerViewController* picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:typesFor(options)
                                                                                                             asCopy:YES];
        picker.allowsMultipleSelection = multiple ? YES : NO;
        for (NSURL* url in runPicker(picker, options)) {
            if (!url.isFileURL) continue;
            out.push_back(pathFromURL(url));
            if (!multiple) break;
        }
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "open dialog failed: {}", e.what());
        out.clear();
    } catch (...) {
        ST_LOG_ERROR("ui", "open dialog failed");
        out.clear();
    }
    return out;
}

std::filesystem::path folder(Window* owner, const Options& options) {
    (void)owner;
    try {
        UIDocumentPickerViewController* picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]
                                                                                                             asCopy:NO];
        picker.allowsMultipleSelection = NO;
        NSURL* url = runPicker(picker, options).firstObject;
        if (!url || !url.isFileURL) return {};
        [url startAccessingSecurityScopedResource];   // kept open for the life of the process
        [openFolders() addObject:url];
        storeBookmark(url);
        return pathFromURL(url);
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "folder dialog failed: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("ui", "folder dialog failed");
    }
    return {};
}

// Not declared in FileDialog.h (see the file comment): re-opens the folders picked in earlier launches.
std::vector<std::pair<std::filesystem::path, std::filesystem::path>> restoreFolderAccess() {
    std::vector<std::pair<std::filesystem::path, std::filesystem::path>> out;
    try {
        NSUserDefaults* ud = NSUserDefaults.standardUserDefaults;
        NSMutableArray* keep = [NSMutableArray array];
        for (id e in [ud arrayForKey:kBookmarksKey] ?: @[]) {
            if (![e isKindOfClass:[NSDictionary class]]) continue;
            NSData* bm = ((NSDictionary*)e)[@"bookmark"];
            if (![bm isKindOfClass:[NSData class]]) continue;
            BOOL stale = NO;
            NSError* err = nil;
            NSURL* url = [NSURL URLByResolvingBookmarkData:bm options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:&err];
            if (!url) {
                ST_LOG_INFO("ui", "folder bookmark dropped: {}", err ? err.localizedDescription.UTF8String : "?");
                continue;
            }
            if (![openFolders() containsObject:url]) {
                [url startAccessingSecurityScopedResource];
                [openFolders() addObject:url];
            }
            NSString* saved = ((NSDictionary*)e)[@"path"];
            const std::filesystem::path now = pathFromURL(url);
            out.emplace_back([saved isKindOfClass:[NSString class]] && saved.length ? std::filesystem::path(saved.UTF8String) : now, now);
            [keep addObject:e];
            if (stale || out.back().first != now) {
                NSData* fresh = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
                if (fresh) keep[keep.count - 1] = @{@"path": url.path ?: @"", @"bookmark": fresh};
            }
        }
        [ud setObject:keep forKey:kBookmarksKey];
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "restoring folder access failed: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("ui", "restoring folder access failed");
    }
    return out;
}

} // namespace st::ui::filedialog

#endif // ST_IOS
