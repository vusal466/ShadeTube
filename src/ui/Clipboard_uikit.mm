// The clipboard on iPadOS (ui/Clipboard.h): UIPasteboard.generalPasteboard. Setting is immediate. A read stays asynchronous
// as on Linux: `done` runs later on the main queue (iOS may show its "Paste from ..." prompt while the pasteboard is
// read; reading in a later queue turn keeps the caller's stack clear of that). Never throws; main thread.
#include "ui/Clipboard.h"

#if defined(ST_IOS) && ST_IOS
#import <UIKit/UIKit.h>

#include "core/Log.h"
#include "core/Utf.h"
#include "gfx/Bitmap.h"
#include "ui/Window.h"

#include <exception>
#include <string>
#include <utility>

namespace st::ui::clipboard {

void setText(Window* owner, const std::wstring& text) {
    (void)owner;
    try {
        const std::string utf8 = toUtf8(text);
        NSString* s = [[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding];
        UIPasteboard.generalPasteboard.string = s ? s : @"";
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "clipboard set text failed: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("ui", "clipboard set text failed");
    }
}

void readText(Window* owner, std::function<void(std::wstring text)> done) {
    (void)owner;
    if (!done) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        std::wstring out;
        try {
            UIPasteboard* pb = UIPasteboard.generalPasteboard;
            if (pb.hasStrings) {   // does not trigger the paste prompt
                NSString* s = pb.string;   // nil when another app's content went away meanwhile
                if (s) out = toWide(std::string_view(s.UTF8String ? s.UTF8String : ""));
            }
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "clipboard read failed: {}", e.what());
            out.clear();
        } catch (...) {
            out.clear();
        }
        try {
            done(std::move(out));
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "clipboard paste handler failed: {}", e.what());
        } catch (...) {
            ST_LOG_ERROR("ui", "clipboard paste handler failed");
        }
    });
}

bool setImage(const uint8_t* bgra, int width, int height, int stride) {
    if (!bgra || width <= 0 || height <= 0 || stride < width * 4) return false;
    try {
        gfx::Pixels px;
        px.width = width;
        px.height = height;
        px.stride = stride;
        px.bgra.assign(bgra, bgra + static_cast<size_t>(stride) * static_cast<size_t>(height));
        const std::vector<uint8_t> png = gfx::encodePng(px);
        if (png.empty()) return false;
        NSData* data = [NSData dataWithBytes:png.data() length:png.size()];
        if (!data) return false;
        // Replaces the whole pasteboard content with one item that has a PNG representation.
        UIPasteboard.generalPasteboard.items = @[@{@"public.png": data}];
        return true;
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "clipboard set image failed: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("ui", "clipboard set image failed");
    }
    return false;
}

} // namespace st::ui::clipboard

#endif // ST_IOS
