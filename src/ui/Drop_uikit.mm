// uikit::installFileDrop / dropFiles (WindowUikit.h, D; docs/ipad/PLAN.md P9.3): files dragged in from other apps (Files,
// Slide Over) reach the same Window::onFilesDragOver / onFilesDropped as GTK's file drops on Linux (app/DragDrop.cpp).
//
// UIKit hands over a dragged file only on the drop (NSItemProvider). While the drag hovers, onFilesDragOver gets
// placeholder paths under the temporary folder named after the items (a folder's placeholder is an empty folder), enough
// for the ghost and the targets' highlight; on the drop the hover ends, each item is loaded in place (its security scope
// opened) or as the system's copy, copied into <appData>/Dropped/<time>/ (the system's copy goes away when the load
// returns; a copy of ours keeps a queued file playable after a restart, as dropped-files.json expects), and
// onFilesDropped gets the copies once every item has arrived.
#if defined(ST_IOS) && ST_IOS
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>

#include "core/Log.h"
#include "core/Paths.h"
#include "core/Utf.h"
#include "ui/Window.h"
#include "ui/WindowUikit.h"

#include <exception>
#include <memory>
#include <string>
#include <vector>

namespace st::ui::uikit {
namespace {

// Audio, folders and the playlist files the app imports (M3U, CSV, XSPF as XML, JSON).
NSArray<UTType*>* acceptedTypes() {
    return @[ UTTypeAudio, UTTypeFolder, UTTypePlaylist, UTTypeM3UPlaylist, UTTypeCommaSeparatedText, UTTypeXML, UTTypeJSON ];
}

NSArray<NSString*>* acceptedIdentifiers() {
    NSMutableArray<NSString*>* ids = [NSMutableArray array];
    for (UTType* t in acceptedTypes()) [ids addObject:t.identifier];
    return ids;
}

// The provider's first registered type that is one of ours (nil: the item is not taken).
NSString* typeFor(NSItemProvider* provider) {
    for (NSString* ident in provider.registeredTypeIdentifiers) {
        UTType* t = [UTType typeWithIdentifier:ident];
        if (!t) continue;
        for (UTType* ok in acceptedTypes())
            if ([t conformsToType:ok]) return ident;
    }
    return nil;
}

std::wstring wide(NSString* s) { return s ? toWide(std::string(s.UTF8String ?: "")) : std::wstring(); }

// The item's file name: the suggested name with the type's extension when it has none.
NSString* nameFor(NSItemProvider* provider, NSString* ident) {
    NSString* name = provider.suggestedName.length ? provider.suggestedName : @"Item";
    name = [name stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    UTType* t = [UTType typeWithIdentifier:ident];
    if (name.pathExtension.length == 0 && t && ![t conformsToType:UTTypeFolder] && t.preferredFilenameExtension)
        name = [name stringByAppendingPathExtension:t.preferredFilenameExtension];
    return name;
}

// Placeholders for the hover (names only; a folder's is an empty folder so "is it a folder" holds).
std::vector<std::wstring> placeholders(id<UIDropSession> session) {
    std::vector<std::wstring> out;
    NSString* dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ElectraDropPreview"];
    NSFileManager* fm = NSFileManager.defaultManager;
    for (UIDragItem* item in session.items) {
        NSItemProvider* provider = item.itemProvider;
        NSString* ident = typeFor(provider);
        if (!ident) continue;
        NSString* path = [dir stringByAppendingPathComponent:nameFor(provider, ident)];
        if ([[UTType typeWithIdentifier:ident] conformsToType:UTTypeFolder])
            [fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
        out.push_back(wide(path));
    }
    return out;
}

// <appData>/Dropped/<yyyyMMdd-HHmmss-xxxxxx>: one folder per drop.
NSString* newDropFolder() {
    NSDateFormatter* f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyyMMdd-HHmmss";
    NSString* stamp = [NSString stringWithFormat:@"%@-%06u", [f stringFromDate:[NSDate date]], arc4random_uniform(1000000)];
    NSString* base = [NSString stringWithUTF8String:(paths::appData() / "Dropped").string().c_str()];
    NSString* dir = [base stringByAppendingPathComponent:stamp];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

// Copies `src` (a file or a folder) into `dir` under `name` (" 2", " 3"... when taken). nil when it failed.
NSString* copyInto(NSURL* src, NSString* dir, NSString* name) {
    NSFileManager* fm = NSFileManager.defaultManager;
    NSString* dest = [dir stringByAppendingPathComponent:name];
    for (int n = 2; [fm fileExistsAtPath:dest] && n < 1000; ++n) {
        NSString* stem = [name stringByDeletingPathExtension];
        NSString* ext = name.pathExtension;
        NSString* alt = [NSString stringWithFormat:@"%@ %d", stem, n];
        dest = [dir stringByAppendingPathComponent:ext.length ? [alt stringByAppendingPathExtension:ext] : alt];
    }
    NSError* err = nil;
    if (![fm copyItemAtURL:src toURL:[NSURL fileURLWithPath:dest] error:&err]) {
        ST_LOG_WARN("ui", "drop: copying {} failed: {}", src.path.UTF8String ?: "?",
                    err.localizedDescription.UTF8String ?: "?");
        return nil;
    }
    return dest;
}

// The drop's files to the window (main queue), unless its view has left the screen since.
void deliver(UIView* view, Window* w, NSArray* copied, Point at, NSUInteger asked) {
    if (!view || !view.window || !w || !w->onFilesDropped) return;
    std::vector<std::wstring> paths;
    for (id x in copied)
        if ([x isKindOfClass:NSString.class]) paths.push_back(wide((NSString*)x));
    ST_LOG_INFO("ui", "drop: {} of {} items copied, to the app at {},{}", paths.size(), static_cast<size_t>(asked), at.x, at.y);
    if (paths.empty()) return;
    const auto fn = w->onFilesDropped;
    try {
        fn(paths, at);
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "drop handler failed: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("ui", "drop handler failed: unknown exception");
    }
    Access::requestFrame(*w);
}

void endHover(Window* w) {
    if (w && w->onFilesDragOver) w->onFilesDragOver({}, {}, false);
}

} // namespace
} // namespace st::ui::uikit

namespace ui = st::ui;   // not a using-directive: MacTypes.h has a global Point

@interface STFileDropDelegate : NSObject <UIDropInteractionDelegate>
@property(nonatomic, assign) ui::Window* owner;
@property(nonatomic, weak) UIView* canvas;
@end

@implementation STFileDropDelegate {
    std::vector<std::wstring> _hover;   // this session's placeholders
}

- (ui::Point)pointOf:(id<UIDropSession>)session {
    const float zoom = self.owner && self.owner->zoom() > 0 ? self.owner->zoom() : 1.f;
    return ui::uikit::fromView([session locationInView:self.canvas], zoom);
}

- (BOOL)dropInteraction:(UIDropInteraction*)interaction canHandleSession:(id<UIDropSession>)session {
    if (!self.owner || !self.owner->onFilesDropped || session.localDragSession) return NO;
    return [session hasItemsConformingToTypeIdentifiers:ui::uikit::acceptedIdentifiers()];
}

- (void)dropInteraction:(UIDropInteraction*)interaction sessionDidEnter:(id<UIDropSession>)session {
    _hover = ui::uikit::placeholders(session);
}

- (UIDropProposal*)dropInteraction:(UIDropInteraction*)interaction sessionDidUpdate:(id<UIDropSession>)session {
    if (self.owner && self.owner->onFilesDragOver) {
        try {
            self.owner->onFilesDragOver(_hover, [self pointOf:session], true);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "drop hover failed: {}", e.what());
        }
        ui::uikit::Access::requestFrame(*self.owner);
    }
    return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}

- (void)dropInteraction:(UIDropInteraction*)interaction sessionDidExit:(id<UIDropSession>)session {
    ui::uikit::endHover(self.owner);
}

- (void)dropInteraction:(UIDropInteraction*)interaction sessionDidEnd:(id<UIDropSession>)session {
    ui::uikit::endHover(self.owner);
    _hover.clear();
}

- (void)dropInteraction:(UIDropInteraction*)interaction performDrop:(id<UIDropSession>)session {
    const ui::Point at = [self pointOf:session];
    ui::uikit::endHover(self.owner);   // the drop starts and ends its own drag once the files are here (filesDropped)
    NSMutableArray<NSItemProvider*>* providers = [NSMutableArray array];
    NSMutableArray<NSString*>* types = [NSMutableArray array];
    for (UIDragItem* item in session.items) {
        NSString* ident = ui::uikit::typeFor(item.itemProvider);
        if (!ident) continue;
        [providers addObject:item.itemProvider];
        [types addObject:ident];
    }
    if (providers.count == 0) return;
    NSString* dir = ui::uikit::newDropFolder();
    NSMutableArray* copied = [NSMutableArray array];
    for (NSUInteger i = 0; i < providers.count; ++i) [copied addObject:NSNull.null];
    dispatch_group_t group = dispatch_group_create();
    for (NSUInteger i = 0; i < providers.count; ++i) {
        NSItemProvider* provider = providers[i];
        NSString* ident = types[i];
        NSString* name = ui::uikit::nameFor(provider, ident);
        dispatch_group_enter(group);
        [provider loadInPlaceFileRepresentationForTypeIdentifier:ident
                                               completionHandler:^(NSURL* url, BOOL inPlace, NSError* error) {
                                                   NSString* dest = nil;
                                                   if (url) {
                                                       const BOOL scoped = inPlace && [url startAccessingSecurityScopedResource];
                                                       dest = ui::uikit::copyInto(url, dir, url.lastPathComponent.length ? url.lastPathComponent : name);
                                                       if (scoped) [url stopAccessingSecurityScopedResource];
                                                   } else {
                                                       ST_LOG_WARN("ui", "drop: loading an item failed: {}",
                                                                   error.localizedDescription.UTF8String ?: "?");
                                                   }
                                                   @synchronized(copied) {
                                                       if (dest) copied[i] = dest;
                                                   }
                                                   dispatch_group_leave(group);
                                               }];
    }
    __weak UIView* canvas = self.canvas;
    ui::Window* owner = self.owner;
    const NSUInteger asked = providers.count;
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        ui::uikit::deliver(canvas, owner, copied, at, asked);
    });
}
@end

namespace st::ui::uikit {

void installFileDrop(Window& w, UIView* canvas) {
    if (!canvas) return;
    STFileDropDelegate* delegate = [[STFileDropDelegate alloc] init];
    delegate.owner = &w;
    delegate.canvas = canvas;
    // The interaction keeps its delegate weakly: the view keeps it.
    static char kKey;
    objc_setAssociatedObject(canvas, &kKey, delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [canvas addInteraction:[[UIDropInteraction alloc] initWithDelegate:delegate]];
}

void dropFiles(Window& w, const std::vector<std::wstring>& paths, Point windowPos) {
    UIView* canvas = Access::view(w);
    NSMutableArray<NSURL*>* urls = [NSMutableArray array];
    for (const auto& p : paths) [urls addObject:[NSURL fileURLWithPath:[NSString stringWithUTF8String:toUtf8(p).c_str()]]];
    Window* owner = &w;
    __weak UIView* weakCanvas = canvas;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString* dir = newDropFolder();
        NSMutableArray* copied = [NSMutableArray array];
        for (NSURL* u in urls) {
            NSString* dest = copyInto(u, dir, u.lastPathComponent);
            [copied addObject:dest ?: (id)NSNull.null];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ deliver(weakCanvas, owner, copied, windowPos, urls.count); });
    });
}

} // namespace st::ui::uikit
#endif
