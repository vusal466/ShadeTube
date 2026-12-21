#if defined(ST_IOS) && ST_IOS
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#include "ui/Window.h"
#include "ui/WindowUikit.h"

// ui::Window on iPadOS (docs/ipad/PLAN.md P5.1 / P5.2, docs/ipad/P5-CONTRACT.md): the UIKit counterpart of Window_gtk.cpp.
// Same widgets, layout and painting (Window.cpp), the same events for the same widgets; only the platform half differs.
//
// - One STCanvasView (a UIView) per ui::Window, added to the host view (uikit::setHostView, usually STRootViewController's
//   view) by show(). Frames are painted with cairo into two alternating ARGB32 images (device pixels = the view's bounds
//   times the display scale) and shown as the layer's contents (a CGImage over the cairo pixels, no copy).
// - Frames on demand: the GLib "frame pump" source (as on GTK; the GLib context runs on the main run loop, core/
//   GlibRunLoop_ios.mm) looks at every window before the loop sleeps and calls render(), which only queues a draw and
//   unpauses ONE shared CADisplayLink; its callback paints every window that has a draw queued and pauses itself when no
//   window needs a frame. An idle app runs no link.
// - Input: STCanvasView forwards touches to uikit::TouchController and hardware keys to uikit::KeyboardController; both
//   reach the window through uikit::Access (below), which holds the bodies of GTK's buttonPress / buttonRelease /
//   pointerMoved / wheel / keyPressed / typeChar.
// - No window chrome on iPad: no title bar buttons, edge resize, drag regions, minimize or maximize (always maximized).

#include "core/Log.h"
#include "core/Utf.h"
#include "gfx/Bitmap.h"
#include "gfx/Icons.h"
#include "gfx/ImageCache.h"
#include "gfx/Theme.h"
#include "ui/Acrylic.h"
#include "ui/Anim.h"
#include "ui/Layout.h"
#include "ui/Micro.h"

#include <cairo.h>
#include <glib.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <exception>
#include <memory>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

// ---- Objective-C classes (global namespace) --------------------------------------------------------------------------

// The canvas of one ui::Window. Not exported: other pieces only see it as a UIView* (Access::view).
@interface STCanvasView : UIView
@property(nonatomic, assign) st::ui::Window* owner;   // nullptr once the window is gone
@end

// The CADisplayLink's target.
@interface STFrameDriver : NSObject
- (void)tick:(CADisplayLink*)link;
@end

namespace st::ui {

namespace {

constexpr double kQueuedRetryMs = 500;   // a queued draw nobody consumed for this long is queued again

std::wstring& classNameStorage() {
    static std::wstring name = L"ShadeTube.Window";
    return name;
}

std::vector<Window*>& allWindows() {
    static std::vector<Window*> list;
    return list;
}

bool shown(const Widget* w) {
    for (; w; w = w->parent())
        if (!w->visible()) return false;
    return true;
}

// Modifier and button state as of the latest input event of any window (the platform state of ui::sys is told too).
bool g_ctrl = false, g_shift = false, g_alt = false;
unsigned g_buttons = 0;   // bit n: button n held (GTK's button numbers: 1 left, 2 middle, 3 right, 8 back, 9 forward)

UIView* g_host = nil;             // uikit::setHostView
CGSize g_devHostSize = CGSizeZero;   // uikit::setDevHostSize (dev)
bool g_background = false;        // the app is in the background: every window is cloaked

CADisplayLink* g_link = nil;      // the one frame link, created on first use
bool g_inTick = false;            // inside the link's callback
CFTimeInterval g_tickTarget = 0;  // its targetTimestamp (CACurrentMediaTime's base)
double g_tickPeriodMs = 0;        // its frame interval

// CPU time of the calling thread (ms), for onFramePainted.
double threadCpuMs() {
    timespec ts{};
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
    return static_cast<double>(ts.tv_sec) * 1e3 + static_cast<double>(ts.tv_nsec) / 1e6;
}

unsigned buttonNumber(MouseButton b) {
    switch (b) {
    case MouseButton::Middle: return 2;
    case MouseButton::Right: return 3;
    case MouseButton::Back: return 8;
    case MouseButton::Forward: return 9;
    default: return 1;
    }
}

void noteMods() { uikit::sys::setModifiers(g_ctrl, g_shift, g_alt); }

void noteKeys(uintptr_t keys) {
    g_ctrl = (keys & uikit::kKeyControl) != 0;
    g_shift = (keys & uikit::kKeyShift) != 0;
    noteMods();
}

uintptr_t keysNow() {
    uintptr_t k = 0;
    if (g_shift) k |= uikit::kKeyShift;
    if (g_ctrl) k |= uikit::kKeyControl;
    return k;
}

} // namespace

// ---- the UIKit side of a Window --------------------------------------------------------------------------------------

struct Window::Gtk {
    STCanvasView* view = nil;
    std::unique_ptr<uikit::TouchController> touch;
    std::unique_ptr<uikit::KeyboardController> keyboard;
    cairo_surface_t* image = nullptr;   // the last frame, device pixels
    // The image before it, painted over by the next frame (Window_gtk.cpp's Gtk::spare). A CGImage over a surface keeps
    // one more reference to it while the layer / Core Animation uses it: such a surface is never painted into (paintFrame).
    cairo_surface_t* spare = nullptr;
    int imageW = 0, imageH = 0;
    bool visible = false;               // show() asked and no SW_HIDE since (the view is on the host once there is one)
    bool destroyed = false;             // close() without onCloseRequested
    bool firstShow = true;
    bool drawQueued = false;            // render() asked: the link paints it
    double queuedAt = 0;
    guint holdTimer = 0;
    guint hoverIdle = 0;
    bool pointerInside = false;
    Point pos{};                        // the pointer in window DIPs
    bool captured = false;              // a widget took a press (GTK's implicit grab)
    // A finger's press on a Widget::touchOnLift widget (capture_), not told to it yet: pointerUp does.
    bool lift = false;
    Point liftPos{};
    int liftClicks = 1;
    int viewPxW = 0, viewPxH = 0;       // the view's size in pixels and its display scale the last layout saw
    float viewScale = 0;
    bool homeHidden = false;            // the home indicator state last pushed to the root view controller
};

struct WindowGtkAccess {
    using Gtk = Window::Gtk;

    // ---- scale, size, insets

    static float displayScaleOf(UIView* v) {
        if (v.window) {
            CGFloat s = v.traitCollection.displayScale;
            if (s <= 0) s = v.window.screen.scale;
            if (s > 0) return static_cast<float>(s);
        }
        return 1.f;
    }

    // The view's window screen scale (1 while nothing is on a screen: tests, before the host is in a window).
    static float displayScale(const Window& w) {
        UIView* v = w.gtk_->view;
        if (v && v.window) return displayScaleOf(v);
        if (g_host && g_host.window) return displayScaleOf(g_host);
        return 1.f;
    }

    static UIColor* bgColor() {
        const auto bg = gfx::colors().bgBase;
        return [UIColor colorWithRed:bg.r green:bg.g blue:bg.b alpha:1.0];
    }

    static UIViewController* hostController() {
        for (UIResponder* r = g_host; r; r = r.nextResponder)
            if ([r isKindOfClass:UIViewController.class]) return static_cast<UIViewController*>(r);
        return nil;
    }

    // The status bar / home indicator asked again of the root view controller.
    static void updateChrome() {
        UIViewController* vc = hostController();
        if (!vc) return;
        [UIView animateWithDuration:0.25 animations:^{
            [vc setNeedsStatusBarAppearanceUpdate];
        }];
        [vc setNeedsUpdateOfHomeIndicatorAutoHidden];
    }

    static void syncChrome(Window& w) {
        auto& g = *w.gtk_;
        const bool hidden = w.prefersHomeIndicatorHidden || w.fullscreen_;
        if (hidden != g.homeHidden) {
            g.homeHidden = hidden;
            updateChrome();
        }
    }

    // The safe area (points) in DIPs; a change is announced (onInsetsChanged) and repainted.
    static void updateSafe(Window& w) {
        UIView* v = w.gtk_->view;
        Window::Insets n{};
        if (v && v.superview) {
            const UIEdgeInsets in = v.safeAreaInsets;
            const float z = w.zoom_;
            n.top = static_cast<float>(in.top / z);
            n.left = static_cast<float>(in.left / z);
            n.bottom = static_cast<float>(in.bottom / z);
            n.right = static_cast<float>(in.right / z);
        }
        const Window::Insets& o = w.safe_;
        auto same = [](float a, float b) { return std::abs(a - b) < 0.01f; };
        if (same(o.top, n.top) && same(o.left, n.left) && same(o.bottom, n.bottom) && same(o.right, n.right)) return;
        w.safe_ = n;
        w.noteChange(w.clientRect());
        w.scheduleLayout();
        w.invalidate();
        if (w.onInsetsChanged) {
            const auto fn = w.onInsetsChanged;
            try {
                fn();
            } catch (const std::exception& e) {
                ST_LOG_ERROR("ui", "insets handler failed: {}", e.what());
            }
        }
        kick(w);
    }

    // The view's size or scale may have changed (layoutSubviews, attaching, a trait change): the resize path of GTK's
    // "resize" signal when it did.
    static void viewLayout(Window& w, bool force) {
        auto& g = *w.gtk_;
        UIView* v = g.view;
        if (!v || !v.superview) return;
        const CGSize b = v.bounds.size;
        const float ds = displayScale(w);
        const int pw = static_cast<int>(std::lround(b.width * ds)), ph = static_cast<int>(std::lround(b.height * ds));
        if (force || pw != g.viewPxW || ph != g.viewPxH || ds != g.viewScale) {
            if (g.viewScale > 0 && ds != g.viewScale) gfx::Icons::clear();   // masks rasterised for the old pixel sizes
            g.viewPxW = pw;
            g.viewPxH = ph;
            g.viewScale = ds;
            w.resized();
            w.invalidate();
        }
        updateSafe(w);
        kick(w);
    }

    static void traitsChanged(Window& w, bool scaleChanged, bool styleChanged) {
        if (scaleChanged) {
            gfx::Icons::clear();
            viewLayout(w, true);
        }
        if (styleChanged) {
            uikit::sys::notifySystemAppearanceChanged();
            w.scheduleLayout();
            w.invalidate();
            kick(w);
        }
    }

    // ---- frames

    // A window that needs a frame (and has none queued yet) queues one and wakes the link.
    static void kick(Window& w) {
        if (w.needsFrame()) w.render();
    }

    static void wakeLink() {
        if (g_background) return;
        if (!g_link) {
            STFrameDriver* driver = [[STFrameDriver alloc] init];
            g_link = [CADisplayLink displayLinkWithTarget:driver selector:@selector(tick:)];   // retains the driver
            g_link.preferredFrameRateRange = CAFrameRateRangeMake(30, 120, 120);
            [g_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
        g_link.paused = NO;
    }

    static bool inTick() { return g_inTick; }
    static double tickPeriodMs() { return g_tickPeriodMs; }
    static CFTimeInterval tickTarget() { return g_tickTarget; }

    static void releaseFrame(void* info, const void*, size_t) { cairo_surface_destroy(static_cast<cairo_surface_t*>(info)); }

    // The frame in `image` becomes the layer's contents: a CGImage over its pixels (no copy). The provider owns a
    // reference to the cairo surface, so the pixels outlive the image; paintFrame leaves a surface alone while that
    // reference exists.
    static void present(Window& w) {
        auto& g = *w.gtk_;
        if (!g.image || !g.view || !g.view.superview) return;
        cairo_surface_t* s = g.image;
        const int iw = cairo_image_surface_get_width(s), ih = cairo_image_surface_get_height(s);
        const int stride = cairo_image_surface_get_stride(s);
        unsigned char* data = cairo_image_surface_get_data(s);
        if (!data || iw <= 0 || ih <= 0) return;
        static CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGDataProviderRef provider = CGDataProviderCreateWithData(
            cairo_surface_reference(s), data, static_cast<size_t>(stride) * static_cast<size_t>(ih), &releaseFrame);
        if (!provider) {
            cairo_surface_destroy(s);
            return;
        }
        CGImageRef image = CGImageCreate(static_cast<size_t>(iw), static_cast<size_t>(ih), 8, 32, static_cast<size_t>(stride), space,
                                         static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little),
                                         provider, nullptr, false, kCGRenderingIntentDefault);
        CGDataProviderRelease(provider);
        if (!image) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        g.view.layer.contents = (__bridge id)image;
        [CATransaction commit];
        CGImageRelease(image);
    }

    // The link's callback: paints every window that has a draw queued (or needs a frame), then pauses when none needs one.
    static void linkTick(CADisplayLink* link) {
        g_inTick = true;
        g_tickTarget = link.targetTimestamp;
        g_tickPeriodMs = (link.targetTimestamp - link.timestamp) * 1000.0;
        const std::vector<Window*> windows = allWindows();
        for (Window* w : windows) {
            if (std::find(allWindows().begin(), allWindows().end(), w) == allWindows().end()) continue;   // destroyed meanwhile
            if (w->needsFrame()) w->render();
            auto& g = *w->gtk_;
            if (!g.drawQueued) continue;
            if (!w->isShown() || w->cloaked_) {
                g.drawQueued = false;
                continue;
            }
            w->paintNow();
        }
        g_inTick = false;
        bool more = false;
        for (Window* w : allWindows())
            if (w->gtk_->drawQueued || w->needsFrame()) more = true;
        link.paused = more ? NO : YES;
    }

    // ---- the frame pump: a GLib source that renders every window that needs a frame before the loop sleeps

    static bool anyReady(int* timeoutMs) {
        double wake = 1e300;
        bool ready = false;
        for (Window* w : allWindows()) {
            if (w->needsFrame()) ready = true;
            else wake = std::min(wake, w->nextWakeMs());
        }
        if (timeoutMs) {
            const double now = frame::realNow();
            *timeoutMs = ready ? 0 : wake >= 1e299 ? -1 : static_cast<int>(std::clamp(std::ceil(wake - now), 0.0, 1e9));
        }
        return ready;
    }

    static gboolean pumpPrepare(GSource*, gint* timeout) { return anyReady(timeout); }
    static gboolean pumpCheck(GSource*) { return anyReady(nullptr); }
    static gboolean pumpDispatch(GSource*, GSourceFunc, gpointer) {
        const std::vector<Window*> windows = allWindows();
        for (Window* w : windows)
            if (std::find(allWindows().begin(), allWindows().end(), w) != allWindows().end() && w->needsFrame()) w->render();
        return G_SOURCE_CONTINUE;
    }

    static void ensurePump() {
        static GSource* pump = nullptr;
        if (pump) return;
        static GSourceFuncs funcs = {pumpPrepare, pumpCheck, pumpDispatch, nullptr, nullptr, nullptr};
        pump = g_source_new(&funcs, sizeof(GSource));
        g_source_set_priority(pump, G_PRIORITY_DEFAULT_IDLE);
        g_source_set_name(pump, "ShadeTube frame pump");
        g_source_attach(pump, nullptr);
    }

    // ---- application state: background (no frames) and activation

    static void appBackground(bool on) {
        g_background = on;
        for (Window* w : allWindows()) {
            if (on) w->gtk_->drawQueued = false;
            w->setCloaked(on);
            if (!on) kick(*w);
        }
        if (on && g_link) g_link.paused = YES;
    }

    static void appActive(bool on) {
        for (Window* w : allWindows()) {
            auto& g = *w->gtk_;
            w->active_ = on;
            if (on) {
                w->setOccluded(false);
            } else {
                w->consumedVk_ = 0;   // its key-up goes elsewhere
                if (g.keyboard) {
                    try {
                        g.keyboard->deactivate();
                    } catch (const std::exception& e) {
                        ST_LOG_ERROR("ui", "keyboard deactivate failed: {}", e.what());
                    }
                }
                if (g.captured) captureLost(*w);
            }
            w->invalidate();
            if (on) kick(*w);
        }
    }

    static void ensureObservers() {
        static bool done = false;
        if (done) return;
        done = true;
        g_background = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
        NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
        NSOperationQueue* main = NSOperationQueue.mainQueue;
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:main usingBlock:^(NSNotification* note) {
            (void)note;
            appBackground(true);
        }];
        [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:main usingBlock:^(NSNotification* note) {
            (void)note;
            appBackground(false);
        }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:main usingBlock:^(NSNotification* note) {
            (void)note;
            appActive(true);
        }];
        [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:main usingBlock:^(NSNotification* note) {
            (void)note;
            appActive(false);
        }];
    }

    // ---- hosting

    // The window's canvas goes on the host view (on top of the others), or the host moved.
    static void attach(Window& w) {
        auto& g = *w.gtk_;
        if (!g_host || !g.view || g.destroyed) return;
        if (g.view.superview != g_host) {
            [g.view removeFromSuperview];
            g.view.frame = g_host.bounds;
            [g_host addSubview:g.view];
        } else {
            [g_host bringSubviewToFront:g.view];
        }
        viewLayout(w, true);
        if (g.view.window && ![g.view isFirstResponder]) [g.view becomeFirstResponder];
        updateChrome();
    }

    static void detach(Window& w) {
        auto& g = *w.gtk_;
        if (g.keyboard) {
            try {
                g.keyboard->deactivate();
            } catch (const std::exception& e) {
                ST_LOG_ERROR("ui", "keyboard deactivate failed: {}", e.what());
            }
        }
        if (g.captured) captureLost(w);
        if (g.view) {
            [g.view removeFromSuperview];
            g.view.layer.contents = nil;
        }
        // Hidden: the frame images go; the next frame after showing it again paints a new one.
        if (g.spare) cairo_surface_destroy(std::exchange(g.spare, nullptr));
        if (g.image) cairo_surface_destroy(std::exchange(g.image, nullptr));
        g.imageW = g.imageH = 0;
        g.drawQueued = false;
        g.pointerInside = false;
    }

    static void setHost(UIView* host) {
        if (g_host == host) return;
        g_host = host;
        if (host) host.backgroundColor = bgColor();
        for (Window* w : allWindows())
            if (w->gtk_->visible) attach(*w);
    }

    // ---- what uikit::Access reads of the window's private state

    static bool hasCapture(const Window& w) { return w.capture_ != nullptr; }
    static Widget* captureWidget(const Window& w) { return w.capture_; }
    static std::vector<Widget*> overlays(const Window& w) {
        std::vector<Widget*> out;
        for (const auto& o : w.overlays_) out.push_back(o.widget.get());
        return out;
    }
    static UIView* view(Window& w) { return w.gtk_->view; }
    static uikit::TouchController* touch(Window& w) { return w.gtk_->touch.get(); }
    static uikit::KeyboardController* keyboard(Window& w) { return w.gtk_->keyboard.get(); }

    static void setKeyboardInset(Window& w, float bottomDip) {
        if (std::abs(w.keyboardInset_ - bottomDip) < 0.01f) return;
        w.keyboardInset_ = bottomDip;
        w.noteChange(w.clientRect());
        w.scheduleLayout();
        w.invalidate();
        if (w.onInsetsChanged) {
            const auto fn = w.onInsetsChanged;
            try {
                fn();
            } catch (const std::exception& e) {
                ST_LOG_ERROR("ui", "insets handler failed: {}", e.what());
            }
        }
        kick(w);
    }

    // ---- input

    // WM_MOUSEMOVE
    static void pointerMoved(Window& w, uintptr_t keys) {
        auto& g = *w.gtk_;
        const Point p = g.pos;
        w.setOccluded(false);
        w.simulatedHover_ = false;
        if (w.hold_.owned()) return;   // a press and hold took the gesture: its widget sees no more moves
        if (w.hold_.pending() && !w.hold_.move(p)) {   // moved past the slop: a click / drag after all
            w.holdWidget_ = nullptr;
            w.stopHoldTimer();
        }
        if (w.capture_) {
            w.capture_->onMouseMove(w.makeEvent(w.capture_, p, MouseButton::Left, keys));
            Widget* hit = w.hitTest(p);
            if (w.capture_) w.capture_->hovered_ = (hit == w.capture_);
        } else {
            Widget* hit = w.hitTest(p);
            w.updateHover(hit);
            if (w.hover_) w.hover_->onMouseMove(w.makeEvent(w.hover_, p, MouseButton::Left, keys));
        }
    }

    static void pointerMove(Window& w, Point p, uintptr_t keys) {
        auto& g = *w.gtk_;
        noteKeys(keys);
        const bool entered = !g.pointerInside;
        g.pointerInside = true;
        g.pos = p;
        if (entered && w.onPointerInside) w.onPointerInside(true);
        pointerMoved(w, keys);
        w.invalidate();
        kick(w);
    }

    static void pointerLeave(Window& w) {
        auto& g = *w.gtk_;
        g.pointerInside = false;
        if (!w.capture_ && !w.simulatedHover_) w.updateHover(nullptr);
        if (w.onPointerInside) w.onPointerInside(false);
        w.invalidate();
        kick(w);
    }

    // WM_xBUTTONDOWN / DBLCLK (the body of GTK's buttonPress without the window frame and its own double click detection).
    static bool pointerDown(Window& w, Point p, MouseButton b, int clicks, uintptr_t keys, bool alt) {
        auto& g = *w.gtk_;
        g_alt = alt;
        noteKeys(keys);
        g_buttons |= 1u << buttonNumber(b);
        uikit::sys::setButtons(g_buttons);
        g.pointerInside = true;
        g.pos = p;
        w.setOccluded(false);
        const bool dbl = clicks >= 2 && (b == MouseButton::Left || b == MouseButton::Right || b == MouseButton::Middle);

        if (w.hold_.owned()) return false;   // another press while a press and hold runs: ignored
        if (w.hold_.pending()) {
            w.hold_.cancel();
            w.holdWidget_ = nullptr;
            w.stopHoldTimer();
        }
        Widget* hit = w.hitTest(p);
        w.updateHover(hit);
        w.tipWidget_ = nullptr;
        w.focusVisible_ = false;
        w.navStart_ = hit;
        w.lost_ = {};
        if (w.focus_ && hit != w.focus_) w.setFocus(nullptr);
        bool handled = false;
        g.lift = false;
        for (Widget* t = hit; t && !handled; t = t->parent_) {
            if (!t->enabled_) continue;
            MouseEvent e = w.makeEvent(t, p, b, keys);
            e.clicks = dbl ? 2 : 1;
            if (b == MouseButton::Left && sys::touchFirst() && t->touchOnLift(e.pos)) {
                handled = true;
                w.capture_ = t;
                t->pressed_ = true;
                g.captured = true;
                g.lift = true;
                g.liftPos = p;
                g.liftClicks = e.clicks;
                break;
            }
            w.pressing_ = t;
            const bool took = t->onMouseDown(e);
            const bool gone = !w.pressing_;
            w.pressing_ = nullptr;
            if (gone) {
                handled = true;
                break;
            }
            if (took) {
                handled = true;
                w.capture_ = t;
                t->pressed_ = true;
                g.captured = true;
                if (t->focusable && t->window() == &w) w.setFocus(t);
            }
        }
        if (!handled && (b == MouseButton::Back || b == MouseButton::Forward) && w.onNavButton) w.onNavButton(b);
        if (b == MouseButton::Left && !dbl && !g.lift && w.onHold && w.capture_ && !(keys & (uikit::kKeyControl | uikit::kKeyShift)) && !alt) {
            w.hold_.delayMs = w.holdDelayMs;
            w.hold_.slop = w.holdSlop;
            w.hold_.press(p, frame::realNow());
            w.holdWidget_ = w.capture_;
            w.startHoldTimer(w.holdDelayMs);
        }
        w.invalidate();
        kick(w);
        return w.capture_ != nullptr;
    }

    // WM_xBUTTONUP
    static void pointerUp(Window& w, Point p, MouseButton b, uintptr_t keys) {
        auto& g = *w.gtk_;
        noteKeys(keys);
        g_buttons &= ~(1u << buttonNumber(b));
        uikit::sys::setButtons(g_buttons);
        g.pos = p;
        if (w.hold_.owned()) {
            if (b != MouseButton::Left) return;   // another button's release
            const bool ended = w.hold_.taken();
            w.hold_.release();
            w.releasePressed();
            g.captured = false;
            w.updateHover(w.hitTest(p));
            if (ended && w.onHoldEnd) {
                const auto fn = w.onHoldEnd;
                fn();
            }
            w.invalidate();
            kick(w);
            return;
        }
        if (w.hold_.pending()) {
            w.hold_.cancel();
            w.holdWidget_ = nullptr;
            w.stopHoldTimer();
        }
        if (Widget* t = w.capture_) {
            w.capture_ = nullptr;
            t->pressed_ = false;
            g.captured = false;
            bool release = true;
            if (std::exchange(g.lift, false)) {   // the tap's press, held back until now (Widget::touchOnLift)
                MouseEvent e = w.makeEvent(t, g.liftPos, b, keys);
                e.clicks = g.liftClicks;
                w.pressing_ = t;
                const bool took = t->onMouseDown(e);
                release = took && w.pressing_;   // false: not taken, or the handler destroyed it
                w.pressing_ = nullptr;
                if (release && t->focusable && t->window() == &w) w.setFocus(t);
            }
            if (release) t->onMouseUp(w.makeEvent(t, p, b, keys));
            w.updateHover(w.hitTest(p));
        }
        w.invalidate();
        kick(w);
    }

    // WM_CAPTURECHANGED to another window: a hold ends, the pressed widget sees its release outside.
    static void captureLost(Window& w) {
        auto& g = *w.gtk_;
        g.captured = false;
        const bool told = !std::exchange(g.lift, false);   // onMouseDown ran (not held back for the lift)
        if (w.hold_.state() != HoldGesture::State::Idle) {
            const bool ended = w.hold_.taken(), owned = w.hold_.owned();
            w.hold_.cancel();
            w.holdWidget_ = nullptr;
            w.stopHoldTimer();
            if (Widget* t = owned ? w.capture_ : nullptr) {
                w.capture_ = nullptr;
                t->pressed_ = false;
                t->onMouseUp(w.makeEvent(t, {-1e6f, -1e6f}, MouseButton::Left, 0));
            }
            if (ended && w.onHoldEnd) {
                const auto fn = w.onHoldEnd;
                fn();
            }
        }
        if (Widget* t = w.capture_) {
            w.capture_ = nullptr;
            t->pressed_ = false;
            if (told) t->onPressCancel();
        }
        w.invalidate();
    }

    static void cancelPress(Window& w) {
        captureLost(w);
        kick(w);
    }

    // A wheel turn at window point p (DIPs) for the widgets under it, innermost first (WM_MOUSEWHEEL's walk).
    static bool wheel(Window& w, Point p, float wy, float wx, uintptr_t keys) {
        bool taken = false;
        for (Widget* t = w.hitTest(p); t; t = t->parent_) {
            if (t->enabled_ && t->onWheel(wy, wx, w.makeEvent(t, p, MouseButton::Middle, keys))) {
                taken = true;
                break;
            }
        }
        w.invalidate();
        return taken;
    }

    static bool wheelInput(Window& w, Point p, float wy, float wx, uintptr_t keys, bool directPixels) {
        noteKeys(keys);
        w.setOccluded(false);
        if (wy != 0 && (keys & uikit::kKeyControl) && w.onCtrlWheel && w.onCtrlWheel(wy)) {
            w.invalidate();
            kick(w);
            return true;
        }
        bool taken = false;
        if (directPixels) {
            ScopedTouchScrollPixels direct;   // wy / wx are DIPs of finger movement
            taken = wheel(w, p, wy, wx, keys);
        } else {
            taken = wheel(w, p, wy, wx, keys);
        }
        kick(w);
        return taken;
    }

    static gboolean holdFired(gpointer data) {
        auto& w = *static_cast<Window*>(data);
        w.gtk_->holdTimer = 0;
        try {
            w.holdTimer();
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "hold handler failed: {}", e.what());
        }
        kick(w);
        return G_SOURCE_REMOVE;
    }

    static gboolean hoverIdle(gpointer data) {
        auto& w = *static_cast<Window*>(data);
        auto& g = *w.gtk_;
        g.hoverIdle = 0;
        if (g.pointerInside) {
            try {
                pointerMoved(w, keysNow());
            } catch (const std::exception& e) {
                ST_LOG_ERROR("ui", "mouse move handler failed: {}", e.what());
            }
            kick(w);
        }
        return G_SOURCE_REMOVE;
    }

    // ---- keys

    // WM_CHAR: a typed character for the focused widget of the focus scope.
    static void typeChar(Window& w, uint32_t ch) {
        Widget* f = w.inScope(w.focus_) && shown(w.focus_) ? w.focus_ : nullptr;
        if (!f) return;
        if (ch >= 32 || ch == 8 || ch == 13 || ch == 27 || ch == 1 || ch == 3 || ch == 22 || ch == 24 || ch == 26) {
            f->onChar(static_cast<wchar_t>(ch));
            w.invalidate();
        }
    }

    // The body of GTK's keyPressed: dispatchKey, then the control characters of WM_CHAR. Printable text is not typed here:
    // it arrives through typeChar (the text input).
    static bool keyDown(Window& w, const KeyEvent& ke) {
        KeyEvent e = ke;
        g_ctrl = e.ctrl;
        g_shift = e.shift;
        g_alt = e.alt;
        // The modifier keys themselves: the state after them (GetKeyState inside the handlers).
        if (e.vk == VK_CONTROL) g_ctrl = true;
        if (e.vk == VK_SHIFT) g_shift = true;
        if (e.vk == VK_MENU) g_alt = true;
        noteMods();
        w.setOccluded(false);
        if (e.vk == VK_ESCAPE && w.hold_.taken()) {
            w.endHold();
            kick(w);
            return true;
        }
        const bool activationKey = e.vk == VK_RETURN || e.vk == VK_SPACE;
        bool handled = false;
        if (e.repeat && activationKey && e.vk == w.consumedVk_) {
            handled = true;
        } else if (e.vk) {
            try {
                handled = w.dispatchKey(e);
            } catch (const std::exception& ex) {
                ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
                handled = true;
            }
            if (activationKey && !e.repeat) w.consumedVk_ = handled ? e.vk : 0;
        }
        w.invalidate();
        if (handled) {
            kick(w);
            return true;
        }
        uint32_t ctl = 0;
        if (e.vk == VK_BACK) ctl = e.ctrl ? 127 : 8;
        else if (e.vk == VK_RETURN) ctl = 13;
        else if (e.vk == VK_ESCAPE) ctl = 27;
        else if (e.ctrl && !e.alt && e.vk >= 'A' && e.vk <= 'Z') ctl = e.vk - 'A' + 1;
        bool taken = false;
        if (ctl) {
            try {
                typeChar(w, ctl);
            } catch (const std::exception& ex) {
                ST_LOG_ERROR("ui", "char handler failed: {}", ex.what());
            }
            taken = true;
        }
        kick(w);
        return taken || e.vk == VK_TAB;   // never the system's focus moves
    }

    static void keyUp(Window& w, UINT vk) {
        if (vk == VK_CONTROL) g_ctrl = false;
        if (vk == VK_SHIFT) g_shift = false;
        if (vk == VK_MENU) g_alt = false;
        noteMods();
        if (vk == w.consumedVk_) w.consumedVk_ = 0;
    }

    static bool caretRect(Window& w, Rect* out) {
        Widget* f = w.inScope(w.focus_) ? w.focus_ : nullptr;
        Rect r;
        if (!f || !f->caretRect(r)) return false;
        if (out) *out = r;
        return true;
    }
};

// ---- uikit::Access, the other pieces' way in --------------------------------------------------------------------------

namespace uikit {

namespace {
template <class F>
void guarded(const char* what, F&& f) {
    try {
        f();
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "{} failed: {}", what, e.what());
    }
}
} // namespace

void Access::pointerMove(Window& w, Point p, uintptr_t keys) {
    guarded("mouse move handler", [&] { WindowGtkAccess::pointerMove(w, p, keys); });
}

bool Access::pointerDown(Window& w, Point p, MouseButton b, int clicks, uintptr_t keys, bool alt) {
    bool took = false;
    guarded("input handler", [&] { took = WindowGtkAccess::pointerDown(w, p, b, clicks, keys, alt); });
    return took;
}

void Access::pointerUp(Window& w, Point p, MouseButton b, uintptr_t keys) {
    guarded("input handler", [&] { WindowGtkAccess::pointerUp(w, p, b, keys); });
}

void Access::pointerLeave(Window& w) {
    guarded("pointer handler", [&] { WindowGtkAccess::pointerLeave(w); });
}

void Access::cancelPress(Window& w) {
    guarded("input handler", [&] { WindowGtkAccess::cancelPress(w); });
}

bool Access::hasCapture(const Window& w) { return WindowGtkAccess::hasCapture(w); }
bool Access::holdTaken(const Window& w) { return w.holdTaken(); }
Widget* Access::captureWidget(const Window& w) { return WindowGtkAccess::captureWidget(w); }
std::vector<Widget*> Access::overlays(const Window& w) { return WindowGtkAccess::overlays(w); }

bool Access::wheel(Window& w, Point p, float wy, float wx, uintptr_t keys, bool directPixels) {
    bool taken = false;
    guarded("wheel handler", [&] { taken = WindowGtkAccess::wheelInput(w, p, wy, wx, keys, directPixels); });
    return taken;
}

bool Access::keyDown(Window& w, const KeyEvent& e) {
    bool taken = false;
    guarded("key handler", [&] { taken = WindowGtkAccess::keyDown(w, e); });
    return taken;
}

void Access::keyUp(Window& w, UINT vk) { WindowGtkAccess::keyUp(w, vk); }

void Access::typeChar(Window& w, uint32_t ch) {
    guarded("char handler", [&] {
        WindowGtkAccess::typeChar(w, ch);
        WindowGtkAccess::kick(w);
    });
}

bool Access::caretRect(Window& w, Rect* out) { return WindowGtkAccess::caretRect(w, out); }

void Access::requestFrame(Window& w) {
    w.invalidate();
    WindowGtkAccess::kick(w);
}

Window* Access::activeWindow() {
    if (g_host) {
        for (UIView* v in g_host.subviews.reverseObjectEnumerator) {
            if (![v isKindOfClass:STCanvasView.class]) continue;
            Window* w = static_cast<STCanvasView*>(v).owner;
            if (w && w->isShown()) return w;
        }
    }
    return nullptr;
}

UIView* Access::view(Window& w) { return WindowGtkAccess::view(w); }
TouchController* Access::touch(Window& w) { return WindowGtkAccess::touch(w); }
KeyboardController* Access::keyboard(Window& w) { return WindowGtkAccess::keyboard(w); }

void Access::setKeyboardInset(Window& w, float bottomDip) { WindowGtkAccess::setKeyboardInset(w, bottomDip); }

void setHostView(UIView* host) { WindowGtkAccess::setHost(host); }

void setDevHostSize(float widthPt, float heightPt) { g_devHostSize = CGSizeMake(widthPt, heightPt); }

} // namespace uikit

// ---- Window ----------------------------------------------------------------------------------------------------------

void Window::setClassName(std::wstring name) {
    if (!name.empty()) classNameStorage() = std::move(name);
}

const std::wstring& Window::className() { return classNameStorage(); }

const std::vector<Window*>& Window::all() { return allWindows(); }

void* Window::gtkWindow() const { return gtk_ ? (__bridge void*)gtk_->view : nullptr; }

Window::Window(const WindowOptions& options) : gtk_(std::make_unique<Gtk>()), options_(options) {
    using A = WindowGtkAccess;
    zoom_ = std::clamp(options.zoom, 0.5f, 3.f);
    tipMaterial_ = std::make_unique<Acrylic>();
    allWindows().push_back(this);
    auto& g = *gtk_;
    // Headless until it is on the host view (tests that only renderToPng): the asked size at scale 1.
    scale_ = zoom_;
    widthDip_ = options.width / zoom_;
    heightDip_ = options.height / zoom_;
    A::ensureObservers();
    A::ensurePump();
    cloaked_ = g_background;
    const CGRect frame = g_host ? g_host.bounds : CGRectMake(0, 0, options.width, options.height);
    g.view = [[STCanvasView alloc] initWithFrame:frame];
    g.view.owner = this;
    g.view.accessibilityLabel = [NSString stringWithUTF8String:toUtf8(options.title).c_str()];
    g.touch = std::make_unique<uikit::TouchController>(*this, g.view);
    g.touch->installRecognizers();
    g.keyboard = std::make_unique<uikit::KeyboardController>(*this, g.view);
    uikit::installFileDrop(*this, g.view);
    applyTheme();
    if (options.backdrop) setBackdrop(true);
    noteChange(clientRect());
    scheduleLayout();
}

Window::~Window() {
    onHoldEnd = nullptr;
    onDestroyed = nullptr;
    hold_.cancel();
    overlays_.clear();
    exiting_.clear();
    root_.reset();
    graveyard_.clear();
    std::erase(allWindows(), this);
    auto& g = *gtk_;
    if (g.holdTimer) g_source_remove(g.holdTimer);
    if (g.hoverIdle) g_source_remove(g.hoverIdle);
    g.touch.reset();
    g.keyboard.reset();
    if (g.view) {
        g.view.owner = nullptr;
        [g.view removeFromSuperview];
        g.view.layer.contents = nil;
        g.view = nil;
    }
    if (g.image) cairo_surface_destroy(g.image);
    if (g.spare) cairo_surface_destroy(g.spare);
    if (g_link && allWindows().empty()) g_link.paused = YES;
}

void Window::setCloaked(bool on) {
    if (on == cloaked_) return;
    cloaked_ = on;
    ST_LOG_INFO("ui", "window {}", on ? "in the background: frames paused" : "visible again");
    if (!on) invalidate();
}

void Window::setOccluded(bool on) {
    if (on == occluded_) return;
    occluded_ = on;
    if (!on) invalidate();
}

void Window::visibilityChanged() {
    for (Window* w : allWindows()) {
        w->occluded_ = false;
        w->invalidate();
    }
}

// The windows stack on one host view; a covered window just paints (cheap enough, and only when it changes).
bool Window::coveredByOthers() const { return false; }

bool Window::userCanSee() const { return isShown() && !cloaked_ && !occluded_; }

void Window::frameNow() {
    setOccluded(false);
    dirty_ = true;
    render();
}

// The text input's caret: the keyboard controller looks at the focused widget and tells the system.
void Window::placeImeWindows() {
    auto& g = *gtk_;
    if (!g.keyboard) return;
    try {
        g.keyboard->sync();
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "keyboard sync failed: {}", e.what());
    }
}

void Window::show(int cmd) {
    using A = WindowGtkAccess;
    auto& g = *gtk_;
    if (!g.view || g.destroyed) return;
    switch (cmd) {
    case SW_HIDE:
        g.visible = false;
        A::detach(*this);
        A::updateChrome();
        return;
    case SW_MINIMIZE:
    case SW_SHOWMINIMIZED:
    case SW_SHOWMINNOACTIVE:
        return;   // iPadOS windows cannot be minimized
    default:
        break;   // SW_SHOW, SW_SHOWNORMAL, SW_SHOWMAXIMIZED (always), SW_RESTORE, SW_SHOWNA...: shown
    }
    if (g.firstShow) active_ = true;
    g.firstShow = false;
    g.visible = true;
    if (!g_host) ST_LOG_WARN("ui", "Window::show before uikit::setHostView: the window appears once there is a host view");
    A::attach(*this);
    frameNow();
}

void Window::close() {
    auto& g = *gtk_;
    if (g.destroyed) return;
    if (onCloseRequested) {
        const auto fn = onCloseRequested;   // the app decides (hide, quit)
        fn();
        return;
    }
    g.visible = false;
    WindowGtkAccess::detach(*this);
    g.destroyed = true;
    WindowGtkAccess::updateChrome();
    if (onDestroyed) {
        const auto fn = onDestroyed;   // may delete this window: nothing of it is touched afterwards
        fn();
    }
}

void Window::applyTheme() {
    auto& g = *gtk_;
    UIColor* bg = WindowGtkAccess::bgColor();
    if (g.view) g.view.backgroundColor = bg;
    if (g_host) g_host.backgroundColor = bg;
    WindowGtkAccess::updateChrome();   // the status bar style follows the theme
    noteChange(clientRect());
    scheduleLayout();
    invalidate();
}

// No system backdrop on iPadOS (Mica is Windows 11's).
Window::BackdropAvailability Window::backdropAvailability() { return BackdropAvailability::NeedsWindows11; }

void Window::setBackdrop(bool on) {
    backdropWanted_ = on;
    updateBackdrop();
}

bool Window::backdropLive() const { return false; }

void Window::updateBackdrop() { backdropOn_ = false; }

bool Window::isShown() const {
    const auto& g = *gtk_;
    return g.view && !g.destroyed && g.visible && g.view.superview != nil && !isMinimized();
}

bool Window::needsFrame() const {
    if (!isShown() || cloaked_) return false;
    const double now = frame::realNow();
    // A draw is queued: the display link paints it at the next refresh (looked at again if none came for a while).
    if (gtk_->drawQueued && now - gtk_->queuedAt < kQueuedRetryMs) return false;
    if (now < retryAt_) return false;
    return dirty_ || animating_ || now >= wakeAt_ || now >= areaWakeAt_;
}

double Window::nextWakeMs() const {
    if (!isShown() || cloaked_) return 1e300;
    const double now = frame::realNow();
    if (gtk_->drawQueued) return gtk_->queuedAt + kQueuedRetryMs;
    if (now < retryAt_) return retryAt_;
    return std::min(wakeAt_, areaWakeAt_);
}

// iPadOS windows always fill the screen.
bool Window::isMaximized() const { return true; }
bool Window::isMinimized() const { return false; }
void Window::minimize() {}
void Window::toggleMaximize() {}

void Window::setFullscreen(bool on) {
    auto& g = *gtk_;
    if (on == fullscreen_ || !g.view) return;
    fullscreen_ = on;
    ST_LOG_INFO("ui", "window {} full screen", on ? "enters" : "leaves");
    WindowGtkAccess::syncChrome(*this);
    WindowGtkAccess::updateChrome();
    invalidate();
}

// Animation time of the frame about to be drawn: when the display link's frame is expected on screen (its target
// timestamp, moved into realNow's base), so a glide advances by the same amount per refresh; the plain clock outside a tick.
double Window::frameTime() {
    using A = WindowGtkAccess;
    const double now = frame::realNow();
    if (!A::inTick()) return lastFrameAt_ = now;
    const double period = A::tickPeriodMs();
    if (period < 2 || period > 60) return lastFrameAt_ = now;
    period_ = period;
    double t = now + (A::tickTarget() - CACurrentMediaTime()) * 1000.0;
    if (t < now || t > now + 3 * period) t = now;
    if (t < lastFrameAt_ + period * 0.5) t = std::min(lastFrameAt_ + period, t + period);
    return lastFrameAt_ = t;
}

// A frame is wanted: queued for the display link (it paints it at the next refresh).
void Window::render() {
    graveyard_.clear();
    std::erase_if(exiting_, [](const std::unique_ptr<Widget>& w) {
        auto* layer = dynamic_cast<OverlayLayer*>(w.get());
        return !layer || !layer->exiting();
    });
    auto& g = *gtk_;
    if (!g.view || !isShown()) return;
    g.drawQueued = true;
    g.queuedAt = frame::realNow();
    WindowGtkAccess::wakeLink();
}

void Window::paintNow() {
    graveyard_.clear();
    std::erase_if(exiting_, [](const std::unique_ptr<Widget>& w) {
        auto* layer = dynamic_cast<OverlayLayer*>(w.get());
        return !layer || !layer->exiting();
    });
    gtk_->drawQueued = false;
    const double cpu0 = threadCpuMs();
    bool ok = false;
    try {
        paintFrame();
        WindowGtkAccess::present(*this);
        if (failedFrames_ > 0) ST_LOG_INFO("ui", "frames drawn again after {} failed", failedFrames_);
        failedFrames_ = 0;
        retryAt_ = 0;
        ok = true;
    } catch (const std::exception& e) {
        ++failedFrames_;
        const double delay = std::min(2000.0, 50.0 * static_cast<double>(1 << std::min(failedFrames_ - 1, 6)));
        retryAt_ = frame::realNow() + delay;
        dirty_ = true;
        if (failedFrames_ <= 3 || failedFrames_ % 50 == 0)
            ST_LOG_ERROR("ui", "frame failed ({} in a row, next try in {:.0f} ms): {}", failedFrames_, delay, e.what());
    }
    if (ok && onFramePainted) {
        const auto fn = onFramePainted;
        try {
            fn(threadCpuMs() - cpu0);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "frame hook failed: {}", e.what());
        }
    }
}

void Window::paintFrame() {
    auto& g = *gtk_;
    WindowGtkAccess::syncChrome(*this);
    frame::begin(frameTime());
    // A fling steps before the frame; it asks for more frames while it moves.
    if (g.touch) {
        try {
            if (g.touch->tick(frame::now())) frame::requestNext();
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "touch tick failed: {}", e.what());
        }
    }
    const double dueWake = wakeAt_, dueAreaWake = areaWakeAt_;
    if (frame::realNow() >= wakeAt_) wakeAt_ = 1e300;
    if (frame::realNow() >= areaWakeAt_) {   // invalidateAfterShown(ms, area): always a whole frame here
        areaWakeAt_ = 1e300;
        wakeArea_ = {};
    }
    runLayout();
    const int pw = std::max(1, static_cast<int>(std::lround(widthDip_ * scale_)));
    const int ph = std::max(1, static_cast<int>(std::lround(heightDip_ * scale_)));
    // Every frame paints into the image the frame before last was in (Gtk::spare), unless Core Animation still holds it
    // (a CGImage over it is alive: more than our own reference): then a fresh image is made.
    std::swap(g.image, g.spare);
    if (g.image && (cairo_image_surface_get_width(g.image) != pw || cairo_image_surface_get_height(g.image) != ph ||
                    cairo_surface_get_reference_count(g.image) > 1)) {
        cairo_surface_destroy(g.image);
        g.image = nullptr;
    }
    if (!g.image) {
        g.image = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, pw, ph);
        if (cairo_surface_status(g.image) != CAIRO_STATUS_SUCCESS) {
            cairo_surface_destroy(g.image);
            g.image = nullptr;
            g.imageW = g.imageH = 0;
            wakeAt_ = std::min(wakeAt_, dueWake);
            areaWakeAt_ = std::min(areaWakeAt_, dueAreaWake);
            throw std::runtime_error("frame image could not be created");
        }
    }
    g.imageW = pw;
    g.imageH = ph;
    gfx::ImageCache::get().beginFrame();
    const bool accentAnimating = gfx::Theme::get().tick(frame::now());
    cairo_t* cr = cairo_create(g.image);
    {
        Canvas c(cr, scale_, {pw / scale_, ph / scale_});
        c.setTranslucent(false);
        c.clear(c.surface());
        paintLayers(c);
        paintFocusRing(c);
        paintTooltip(c);
    }
    const cairo_status_t status = cairo_status(cr);
    cairo_destroy(cr);
    cairo_surface_flush(g.image);
    const bool more = frame::consumeRequest() || accentAnimating;
    dirty_ = false;
    animating_ = more;
    if (layoutDirty_) dirty_ = true;
    // The text input follows the focus and the caret (the on-screen keyboard shows / hides).
    if (g.keyboard) {
        try {
            g.keyboard->sync();
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "keyboard sync failed: {}", e.what());
        }
    }
    if (status != CAIRO_STATUS_SUCCESS) throw std::runtime_error(cairo_status_to_string(status));
}

bool Window::renderToPng(const std::wstring& path) {
    const float s = scale();
    const int w = static_cast<int>(widthDip_ * s), h = static_cast<int>(heightDip_ * s);
    ST_LOG_INFO("ui", "renderToPng {}x{} px", w, h);
    if (w <= 0 || h <= 0) return false;
    cairo_surface_t* surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
    if (cairo_surface_status(surface) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(surface);
        ST_LOG_ERROR("ui", "renderToPng: target surface");
        return false;
    }
    frame::begin();
    runLayout();
    cairo_t* cr = cairo_create(surface);
    {
        Canvas c(cr, s, {w / s, h / s});
        c.setTranslucent(false);
        c.clear(c.surface());
        paintLayers(c);
        paintFocusRing(c);
        paintTooltip(c);
    }
    const bool drawn = cairo_status(cr) == CAIRO_STATUS_SUCCESS;
    cairo_destroy(cr);
    cairo_surface_flush(surface);
    bool ok = false;
    if (drawn) {
        gfx::Pixels px;
        px.width = w;
        px.height = h;
        px.stride = w * 4;
        px.bgra.resize(static_cast<size_t>(w) * h * 4);
        const uint8_t* src = cairo_image_surface_get_data(surface);
        const int stride = cairo_image_surface_get_stride(surface);
        for (int y = 0; y < h; ++y)
            std::copy_n(src + static_cast<size_t>(y) * stride, static_cast<size_t>(w) * 4,
                        px.bgra.data() + static_cast<size_t>(y) * px.stride);
        ok = gfx::savePng(px, path);
    }
    cairo_surface_destroy(surface);
    if (!ok) ST_LOG_ERROR("ui", "renderToPng: {}", drawn ? "PNG write failed" : "drawing failed");
    return ok;
}

float Window::dpiScale() const { return WindowGtkAccess::displayScale(*this); }

void Window::setZoom(float zoom) {
    zoom = std::clamp(zoom, 0.5f, 3.f);
    if (zoom == zoom_) return;
    zoom_ = zoom;
    gfx::Icons::clear();
    tipWidget_ = nullptr;
    tipText_.clear();
    tip_.shown = false;
    resized();
    WindowGtkAccess::updateSafe(*this);   // the safe area in DIPs follows the zoom
    invalidate();
}

void Window::simulateKey(const KeyEvent& e) {
    const bool sc = g_ctrl, ss = g_shift, sa = g_alt;
    g_ctrl = e.ctrl;
    g_shift = e.shift;
    g_alt = e.alt;
    noteMods();
    bool handled = false;
    try {
        handled = dispatchKey(e);
        uint32_t ch = 0;
        if (handled) ch = 0;
        else if (e.vk == VK_BACK) ch = e.ctrl ? 127 : 8;
        else if (e.vk == VK_RETURN) ch = 13;
        else if (e.vk == VK_ESCAPE) ch = 27;
        else if (e.ctrl && !e.alt && e.vk >= 'A' && e.vk <= 'Z') ch = e.vk - 'A' + 1;
        else if (e.ch >= 32 && e.ch != 127 && !e.ctrl && !e.alt) ch = e.ch;
        if (ch) WindowGtkAccess::typeChar(*this, ch);
    } catch (const std::exception& ex) {
        ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
    }
    g_ctrl = sc;
    g_shift = ss;
    g_alt = sa;
    noteMods();
    invalidate();
}

void Window::simulateWheel(Point windowPos, float dy, float dx) {
    try {
        WindowGtkAccess::wheel(*this, windowPos, dy, dx, 0);
    } catch (const std::exception& ex) {
        ST_LOG_ERROR("ui", "wheel handler failed: {}", ex.what());
    }
}

void Window::simulateText(std::wstring_view text) {
    try {
        for (const wchar_t ch : text) WindowGtkAccess::typeChar(*this, static_cast<uint32_t>(ch));
    } catch (const std::exception& ex) {
        ST_LOG_ERROR("ui", "char handler failed: {}", ex.what());
    }
    invalidate();
}

// The iPad window is the screen: its size is not the app's to set.
void Window::resizeClient(float widthDip, float heightDip) {
    (void)widthDip;
    (void)heightDip;
}

void Window::resized() {
    auto& g = *gtk_;
    UIView* v = g.view;
    if (v && v.superview && v.bounds.size.width > 0 && v.bounds.size.height > 0) {
        const float ds = WindowGtkAccess::displayScale(*this);
        scale_ = ds * zoom_;
        widthDip_ = static_cast<float>(v.bounds.size.width) / zoom_;
        heightDip_ = static_cast<float>(v.bounds.size.height) / zoom_;
        v.layer.contentsScale = ds;
        ST_LOG_DEBUG("ui", "resized: {}x{} pt @ scale {}", v.bounds.size.width, v.bounds.size.height, ds);
    } else {
        scale_ = zoom_;
        widthDip_ = options_.width / zoom_;
        heightDip_ = options_.height / zoom_;
    }
    noteChange(clientRect());
    scheduleLayout();
}

void Window::refreshHover() {
    auto& g = *gtk_;
    if (!g.pointerInside || g.hoverIdle) return;
    g.hoverIdle = g_idle_add(&WindowGtkAccess::hoverIdle, this);
}

MouseEvent Window::makeEvent(Widget* target, Point windowPos, MouseButton b, uintptr_t keys) const {
    MouseEvent e;
    e.windowPos = windowPos;
    e.pos = target ? target->fromWindow(windowPos) : windowPos;
    e.button = b;
    e.ctrl = (keys & uikit::kKeyControl) != 0;
    e.shift = (keys & uikit::kKeyShift) != 0;
    e.alt = g_alt;
    return e;
}

// The touch's capture ends with its release; giving the "capture" up early is WM_CAPTURECHANGED.
void Window::releaseMouseCapture() {
    if (gtk_->captured) WindowGtkAccess::captureLost(*this);
}

void Window::startHoldTimer(double ms) {
    auto& g = *gtk_;
    if (g.holdTimer) g_source_remove(g.holdTimer);
    g.holdTimer = g_timeout_add(static_cast<guint>(std::max(1.0, ms)), &WindowGtkAccess::holdFired, this);
}

void Window::stopHoldTimer() {
    auto& g = *gtk_;
    if (g.holdTimer) g_source_remove(g.holdTimer);
    g.holdTimer = 0;
}

} // namespace st::ui

// ---- Objective-C implementations -------------------------------------------------------------------------------------

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wdeprecated-implementations"

@implementation STFrameDriver
- (void)tick:(CADisplayLink*)link {
    try {
        st::ui::WindowGtkAccess::linkTick(link);
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "frame link failed: {}", e.what());
    }
}
@end

@implementation STCanvasView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = YES;
        self.multipleTouchEnabled = YES;
        self.clearsContextBeforeDrawing = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.layer.opaque = YES;
        self.layer.contentsGravity = kCAGravityTopLeft;   // a stale frame during a resize is not stretched
        self.layer.magnificationFilter = kCAFilterNearest;
    }
    return self;
}

- (BOOL)canBecomeFirstResponder { return YES; }

- (st::ui::uikit::TouchController*)touchController {
    return _owner ? st::ui::uikit::Access::touch(*_owner) : nullptr;
}

- (st::ui::uikit::KeyboardController*)keyboardController {
    return _owner ? st::ui::uikit::Access::keyboard(*_owner) : nullptr;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_owner) st::ui::WindowGtkAccess::viewLayout(*_owner, false);
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (_owner && self.window) {
        st::ui::WindowGtkAccess::viewLayout(*_owner, true);
        if (![self isFirstResponder]) [self becomeFirstResponder];   // hardware keys come to the canvas
    }
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    if (_owner) st::ui::WindowGtkAccess::updateSafe(*_owner);
}

- (void)traitCollectionDidChange:(UITraitCollection*)previous {
    [super traitCollectionDidChange:previous];
    if (!_owner || !previous) return;
    const bool scale = previous.displayScale != self.traitCollection.displayScale;
    const bool style = previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle;
    if (scale || style) st::ui::WindowGtkAccess::traitsChanged(*_owner, scale, style);
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (auto* c = [self touchController]) {
        try {
            c->touchesBegan(touches, event);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "touch handler failed: {}", e.what());
        }
        return;
    }
    [super touchesBegan:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (auto* c = [self touchController]) {
        try {
            c->touchesMoved(touches, event);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "touch handler failed: {}", e.what());
        }
        return;
    }
    [super touchesMoved:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (auto* c = [self touchController]) {
        try {
            c->touchesEnded(touches, event);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "touch handler failed: {}", e.what());
        }
        return;
    }
    [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (auto* c = [self touchController]) {
        try {
            c->touchesCancelled(touches, event);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "touch handler failed: {}", e.what());
        }
        return;
    }
    [super touchesCancelled:touches withEvent:event];
}

- (void)pressesBegan:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
    bool took = false;
    if (auto* k = [self keyboardController]) {
        try {
            took = k->pressesBegan(presses, event);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "key handler failed: {}", e.what());
            took = true;
        }
    }
    if (!took) [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
    bool took = false;
    if (auto* k = [self keyboardController]) {
        try {
            took = k->pressesEnded(presses, event);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "key handler failed: {}", e.what());
            took = true;
        }
    }
    if (!took) [super pressesEnded:presses withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
    bool took = false;
    if (auto* k = [self keyboardController]) {
        try {
            took = k->pressesCancelled(presses, event);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("ui", "key handler failed: {}", e.what());
            took = true;
        }
    }
    if (!took) [super pressesCancelled:presses withEvent:event];
}

@end

@implementation STRootViewController {
    UIView* _devHost;   // setDevHostSize's box (dev), nil normally
}

- (void)loadView {
    UIView* v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1024, 768)];
    v.backgroundColor = st::ui::WindowGtkAccess::bgColor();
    v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if (st::ui::g_devHostSize.width > 0 && st::ui::g_devHostSize.height > 0) {
        v.backgroundColor = UIColor.blackColor;   // outside the box
        _devHost = [[UIView alloc] initWithFrame:CGRectMake(0, 0, st::ui::g_devHostSize.width, st::ui::g_devHostSize.height)];
        _devHost.clipsToBounds = YES;
        _devHost.backgroundColor = st::ui::WindowGtkAccess::bgColor();
        [v addSubview:_devHost];
        ST_LOG_INFO("ui", "dev: the window is a {} x {} pt box", st::ui::g_devHostSize.width, st::ui::g_devHostSize.height);
    }
    self.view = v;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    st::ui::uikit::setHostView(_devHost ? _devHost : self.view);
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return st::gfx::Theme::get().isLight() ? UIStatusBarStyleDarkContent : UIStatusBarStyleLightContent;
}

- (UIStatusBarAnimation)preferredStatusBarUpdateAnimation { return UIStatusBarAnimationFade; }

- (BOOL)prefersStatusBarHidden {
    st::ui::Window* w = st::ui::uikit::Access::activeWindow();
    return w && w->isFullscreen();
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    st::ui::Window* w = st::ui::uikit::Access::activeWindow();
    return w && (w->prefersHomeIndicatorHidden || w->isFullscreen());
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }

- (NSArray<UIKeyCommand*>*)keyCommands { return st::ui::uikit::mainKeyCommands(); }

- (void)stKeyCommand:(UIKeyCommand*)command {
    try {
        st::ui::uikit::performKeyCommand(command);
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "key command failed: {}", e.what());
    }
}

@end

#pragma clang diagnostic pop

#endif   // ST_IOS
