// uikit::TouchController (docs/ipad/P5-CONTRACT.md, PLAN.md P5.3): UIKit touches -> the pointer events the shared widgets
// already understand (the same ones Window_gtk.cpp's buttonPress / buttonRelease / scroll produce), through uikit::Access.
//
//   one finger / Pencil   down = pointerMove + pointerDown(Left); a tap = down + up at the same place; moving past the slop
//                         either keeps dragging (the pressed widget or an ancestor has Widget::touchDrag) or cancels the
//                         press and scrolls (Access::wheel(directPixels = true), content follows the finger 1:1), with a
//                         UIScrollView-like fling when the finger lifts (tick()).
//   long press (0.45 s)   the window's own press and hold (song preview) when it took the gesture; else the pressed widget
//                         (or an ancestor) may keep it (Widget::onTouchHold: a song row, a queue row): the moves that
//                         follow are a mouse drag and the lift a release, a light haptic marks it; else a right click.
//   two-finger tap        a right click at the centroid. Pinch and two-finger pans are ignored.
//   swipe                 a pan (horizontal or vertical, once locked) is first offered to Window::onTouchSwipe (the back swipe from the
//                         left edge, the sidebar dragged narrower / wider); taken, it is reported there and scrolls nothing.
//                         A horizontal one it declined scrolls; if its first move scrolled nothing (no shelf under the
//                         finger) it is offered once more, TouchSwipe::unclaimed (the back swipe from anywhere on a page).
//   indirect pointer      a mouse / trackpad click (UITouch.type): Left / Right by UIEvent.buttonMask, never pans; hover
//                         (UIHoverGestureRecognizer) and trackpad / wheel scrolling (UIPanGestureRecognizer in scroll mode).
//
// Sign conventions of Access::wheel (Window_gtk.cpp's wheel(): Windows' sign): wy > 0 = away from the user = content moves
// toward its start (down on screen); a finger moving down therefore sends wy = +dy. The horizontal wheel is mirrored:
// GTK's dx > 0 (scroll right = content moves left) arrives as wx = dx, and Layout / HomeWidgets treat wx > 0 as "toward the
// end" (HomeWidgets' shelf: notches = -dx; ScrollPhysics: positive notches = toward the start). A finger moving left moves
// content left = toward the end, so wx = -dx_finger (a finger moving right sends wx < 0).
//
// TouchController declares no private state (WindowUikit.h), so its state lives in a file-local Impl found by `this`.
#if defined(ST_IOS) && ST_IOS
#import <UIKit/UIKit.h>

#include "core/Log.h"
#include "ui/Anim.h"
#include "ui/ScrollPhysics.h"
#include "ui/Widget.h"
#include "ui/WindowUikit.h"

#include <algorithm>
#include <cmath>
#include <exception>
#include <memory>
#include <unordered_map>
#include <vector>

// A gesture recognizer's target (recognizers do not retain their target; Impl keeps these alive).
@interface STTouchTarget : NSObject
@property(nonatomic, copy) void (^handler)(UIGestureRecognizer*);
- (void)fire:(UIGestureRecognizer*)recognizer;
@end

@implementation STTouchTarget
- (void)fire:(UIGestureRecognizer*)recognizer {
    if (self.handler) self.handler(recognizer);
}
@end

namespace st::ui::uikit {

namespace {

constexpr double kPxPerNotch = 60;          // trackpad scrolling in wheel notches (Window_gtk.cpp)
constexpr float kSlopPt = 10;                // movement that ends a tap / a long press (view points)
constexpr float kEdgePt = 32;                // a swipe that starts this close to the left side is an edge swipe (a thumb
                                             // coming off the bezel lands 10-30 pt in)
constexpr double kLongPressMs = 450;         // press and hold -> context menu
constexpr double kLateMs = 60;               // a long-press timer this late waits as long again for queued events
constexpr double kTwoFingerTapMs = 500;      // both fingers up within this of the first finger's touch
constexpr double kVelocityWindowMs = 100;    // pan samples that make the fling velocity
constexpr double kFlingStart = 50;           // DIP/s: slower lifts do not fling
constexpr double kFlingStop = 20;            // DIP/s: the fling ends below this
constexpr double kFlingMax = 8000;           // DIP/s
constexpr double kDecel = 0.998;             // UIScrollView.DecelerationRate.normal: v *= kDecel^ms
constexpr double kDoubleTapMs = 350;         // injected taps: a second tap within this of the first one is a double tap

template <class F>
void guarded(const char* what, F&& f) {
    try {
        f();
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "touch {} failed: {}", what, e.what());
    } catch (...) {
        ST_LOG_ERROR("ui", "touch {} failed: unknown exception", what);
    }
}

float dist(Point a, Point b) { return std::hypot(a.x - b.x, a.y - b.y); }

// UIKeyModifierFlags -> the keys the widgets see: ⌘ and ^ are Ctrl (commandAsCtrl), ⇧ Shift; ⌥ separately.
struct Mods {
    uintptr_t keys = 0;
    bool ctrl = false, shift = false, alt = false;
};
Mods modsFrom(UIKeyModifierFlags f) {
    Mods m;
    m.ctrl = (f & (UIKeyModifierCommand | UIKeyModifierControl)) != 0;
    m.shift = (f & UIKeyModifierShift) != 0;
    m.alt = (f & UIKeyModifierAlternate) != 0;
    if (m.ctrl) m.keys |= kKeyControl;
    if (m.shift) m.keys |= kKeyShift;
    return m;
}

void reportMods(const Mods& m) { sys::setModifiers(m.ctrl, m.shift, m.alt); }

enum class Mode {
    Idle,       // no finger
    Pressed,    // one finger down on its press, undecided (tap / long press / drag / pan)
    Dragging,   // the pressed widget (or an ancestor) has touchDrag: moves go on as pointer moves
    Panning,    // scrolling: the press is cancelled, the finger moves content
    Swiping,    // a horizontal pan Window::onTouchSwipe took: moves and the lift are reported there
    Hold,       // the window's own press and hold took the gesture (song preview): moves and the lift go on as usual
    Held,       // a widget kept the long press (Widget::onTouchHold): moves and the lift go on as a mouse drag's
    Two,        // two fingers down, no movement yet: a two-finger tap if both lift quickly
    Done,       // the gesture is over (long press fired, two-finger tap sent, cancelled): swallow until all fingers are up
};

struct Finger {
    uintptr_t key = 0;
    Point start, cur;
    double startMs = 0;
};

struct Sample {
    double ms;
    float pos;   // along the locked axis
};

struct Fling {
    bool active = false;
    bool horizontal = false;
    double v = 0;        // DIP/s along the axis, the finger's sign (down / right = +)
    double lastMs = 0;
    Point at;            // where the wheel is offered
    uintptr_t keys = 0;
};

struct Impl {
    Impl(Window& w, UIView* v) : win(w), view(v) {}
    ~Impl() { teardown(); }

    Window& win;
    __weak UIView* view;
    bool installed = false;
    STTouchTarget* hoverTarget = nil;
    STTouchTarget* scrollTarget = nil;
    UIHoverGestureRecognizer* hover = nil;
    UIPanGestureRecognizer* scrollPan = nil;
    NSTimer* longTimer = nil;
    double longDue = 0;            // when longTimer should fire (frame::realNow())
    int lateFires = 0;             // how often it fired late for this press

    // Finger gesture
    Mode mode = Mode::Idle;
    std::vector<Finger> fingers;   // fingers[0] is the primary one while primaryKey is down
    uintptr_t primaryKey = 0;
    bool primaryDown = false;
    bool sentDown = false;         // a pointerDown(Left) went out for this sequence (pointerLeave at the end)
    Mods mods;
    bool horizontal = false;       // the locked pan axis
    Point panLast;
    Point panAt;                   // where the pan went down: its wheel goes there for the whole pan (and its fling), so
                                   // a finger drifting off the list it scrolls does not hand the scroll to its neighbour
    bool probe = false;            // a horizontal pan onTouchSwipe declined: its first move asks whether anything scrolls
    bool unclaimed = false;        // offerSwipe's TouchSwipe::unclaimed (the probe's second offer)
    Point panStart;                // where the finger went down (the probe's second offer)
    double panStartMs = 0;
    std::vector<Sample> samples;
    Fling fling;
    // Injected taps: our own double-tap count (a real UITouch has tapCount)
    double lastTapMs = -1e12;
    Point lastTapAt;
    // Indirect pointer
    bool ptrDown = false;
    uintptr_t ptrKey = 0;
    MouseButton ptrButton = MouseButton::Left;

    float zoom() const { return win.zoom() > 0 ? win.zoom() : 1.f; }
    float slop() const { return kSlopPt / zoom(); }   // DIPs
    Point toDip(CGPoint p) const { return fromView(p, zoom()); }

    Finger* find(uintptr_t key) {
        for (auto& f : fingers)
            if (f.key == key) return &f;
        return nullptr;
    }

    void teardown() {
        cancelLongPress();
        UIView* v = view;
        if (v) {
            if (hover) [v removeGestureRecognizer:hover];
            if (scrollPan) [v removeGestureRecognizer:scrollPan];
        }
        hover = nil;
        scrollPan = nil;
        hoverTarget = nil;
        scrollTarget = nil;
    }

    // ---- long press ------------------------------------------------------------------------------------------------
    void cancelLongPress() {
        if (longTimer) {
            [longTimer invalidate];
            longTimer = nil;
        }
    }

    void startLongPress() {
        lateFires = 0;
        // The window's own hold (song preview) fires at holdDelayMs; ours must come after it to see holdTaken().
        double ms = kLongPressMs;
        if (win.onHold) ms = std::max(ms, win.holdDelayMs + 50);
        armLongPress(ms);
    }

    void armLongPress(double ms) {
        cancelLongPress();
        longDue = frame::realNow() + ms;
        Impl* self = this;
        NSTimer* t = [NSTimer timerWithTimeInterval:ms / 1000.0
                                            repeats:NO
                                              block:^(NSTimer*) {
                                                  guarded("long press", [&] { self->longPressFired(); });
                                              }];
        longTimer = t;
        [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
    }

    void longPressFired() {
        longTimer = nil;
        if (mode != Mode::Pressed || fingers.empty()) return;
        // The main thread was busy past the due time: a lift from that time may still wait in the run loop (its timers go
        // first), and a short tap would open the menu instead of clicking. Let the queued events in before deciding.
        if (frame::realNow() - longDue > kLateMs && lateFires < 3) {
            ++lateFires;
            armLongPress(kLateMs);
            return;
        }
        if (Access::holdTaken(win)) {   // Window::onHold took the gesture: the press and hold owns it until the lift
            mode = Mode::Hold;
            return;
        }
        const Point p = fingers[0].cur;
        for (Widget* t = Access::captureWidget(win); t; t = t->parent()) {
            if (!t->onTouchHold(p)) continue;
            mode = Mode::Held;
            UIImpactFeedbackGenerator* haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            [haptic impactOccurred];
            Access::requestFrame(win);
            return;
        }
        if (hasTouchDrag()) {   // a finger resting on a slider or a knob: it still has it
            mode = Mode::Dragging;
            return;
        }
        if (Access::hasCapture(win)) Access::cancelPress(win);   // no click
        sys::setButtons(0);
        mode = Mode::Done;
        rightClick(p, mods.keys);
    }

    void rightClick(Point p, uintptr_t keys) {
        Access::pointerMove(win, p, keys);
        Access::pointerDown(win, p, MouseButton::Right, 1, keys, false);
        sys::setButtons(1u << 3);
        Access::pointerUp(win, p, MouseButton::Right, keys);
        sys::setButtons(0);
        sentDown = true;
    }

    // ---- fingers ---------------------------------------------------------------------------------------------------
    void fingerBegan(uintptr_t key, Point p, double ms, int taps, const Mods& m) {
        stopFling();
        sys::noteInput(true);
        mods = m;
        reportMods(m);
        if (find(key)) return;
        if (fingers.empty()) {
            fingers.push_back({key, p, p, ms});
            primaryKey = key;
            primaryDown = true;
            sentDown = true;
            Access::pointerMove(win, p, m.keys);
            Access::pointerDown(win, p, MouseButton::Left, taps >= 2 ? 2 : 1, m.keys, m.alt);
            sys::setButtons(1u << 1);
            mode = Mode::Pressed;
            startLongPress();
            return;
        }
        fingers.push_back({key, p, p, ms});
        if (mode == Mode::Pressed && fingers.size() == 2 && ms - fingers[0].startMs <= kTwoFingerTapMs) {
            // Not a click, not a long press: maybe a two-finger tap.
            cancelLongPress();
            Access::cancelPress(win);
            sys::setButtons(0);
            mode = Mode::Two;
        } else if (mode == Mode::Two || mode == Mode::Pressed) {
            cancelLongPress();
            if (mode == Mode::Pressed) {
                Access::cancelPress(win);
                sys::setButtons(0);
            }
            mode = Mode::Done;
        }
        // Dragging / Panning / Hold / Held: the extra finger is tracked (to know when all are up) but does nothing.
    }

    bool hasTouchDrag() {
        for (Widget* t = Access::captureWidget(win); t; t = t->parent())
            if (t->touchDrag) return true;
        return false;
    }

    void fingerMoved(uintptr_t key, Point p, double ms) {
        Finger* f = find(key);
        if (!f) return;
        f->cur = p;
        const bool primary = primaryDown && key == primaryKey;
        switch (mode) {
        case Mode::Pressed: {
            if (!primary || dist(f->start, p) <= slop()) break;
            cancelLongPress();
            if (hasTouchDrag()) {
                mode = Mode::Dragging;
                Access::pointerMove(win, p, mods.keys);
                break;
            }
            // A pan: the press is released without a click and the finger scrolls. The slop is absorbed (no jump).
            if (Access::hasCapture(win)) Access::cancelPress(win);
            sys::setButtons(0);
            mode = Mode::Panning;
            const float adx = std::abs(p.x - f->start.x), ady = std::abs(p.y - f->start.y);
            horizontal = adx > ady;
            // From the left edge a pan to the right is offered as the back swipe up to ~60 degrees off the horizontal: a
            // thumb coming off the bezel rarely moves straight. Declined, it locks vertical as it would have.
            const bool edgeBias = !horizontal && f->start.x <= edge() && p.x > f->start.x && adx * 2 >= ady;
            if (edgeBias) horizontal = true;
            panLast = p;
            panAt = f->start;
            bool taken = offerSwipe(Window::TouchSwipe::Phase::Begin, f->start, p, 0.f);
            if (!taken && edgeBias) {
                horizontal = false;
                taken = offerSwipe(Window::TouchSwipe::Phase::Begin, f->start, p, 0.f);
            }
            samples.clear();
            samples.push_back({ms, axisPos(p)});
            probe = !taken && horizontal;
            panStart = f->start;
            panStartMs = f->startMs;
            if (taken) {
                mode = Mode::Swiping;
                // The touch-down too: a swipe that locked on its last move (a late frame) still has a velocity.
                if (f->startMs < ms) samples.insert(samples.begin(), {f->startMs, axisPos(f->start)});
            }
            break;
        }
        case Mode::Dragging:
        case Mode::Hold:
        case Mode::Held:
            if (primary) Access::pointerMove(win, p, mods.keys);
            break;
        case Mode::Panning:
            if (primary) pan(p, ms);
            break;
        case Mode::Swiping:
            if (!primary) break;
            samples.push_back({ms, axisPos(p)});
            while (samples.size() > 2 && samples.front().ms < ms - 300) samples.erase(samples.begin());
            offerSwipe(Window::TouchSwipe::Phase::Move, f->start, p, 0.f);
            break;
        case Mode::Two:
            if (dist(f->start, p) > slop()) mode = Mode::Done;   // a pinch / two-finger pan: ignored
            break;
        default: break;
        }
    }

    float axisPos(Point p) const { return horizontal ? p.x : p.y; }
    float edge() const { return kEdgePt / zoom(); }   // DIPs

    void pan(Point p, double ms) {
        const float d = axisPos(p) - axisPos(panLast);
        panLast = p;
        samples.push_back({ms, axisPos(p)});
        while (samples.size() > 2 && samples.front().ms < ms - 300) samples.erase(samples.begin());
        if (d == 0) return;
        const bool scrolled = sendPixels(panAt, d, horizontal, mods.keys);
        if (!probe) return;
        probe = false;
        // Nothing under the finger scrolls sideways (a shelf would have): the page's back swipe may take it from here.
        if (scrolled) return;
        unclaimed = true;
        const bool taken = offerSwipe(Window::TouchSwipe::Phase::Begin, panStart, p, 0.f);
        unclaimed = false;
        if (!taken) return;
        mode = Mode::Swiping;
        if (panStartMs < ms) samples.insert(samples.begin(), {panStartMs, axisPos(panStart)});
    }

    // `d`: the finger's movement along the pan axis in DIPs (down / right = +).
    // True when a widget under `at` took it.
    bool sendPixels(Point at, float d, bool horiz, uintptr_t keys) {
        const ScopedTouchScrollPixels pixels;   // ScrollPhysics reads wy / wx as DIPs of finger movement (1:1)
        // One axis only (locked at the start of the pan): a nested horizontal shelf must not eat the vertical part.
        if (horiz) return Access::wheel(win, at, 0.f, -d, keys, true);
        return Access::wheel(win, at, d, 0.f, keys, true);
    }

    void fingerEnded(uintptr_t key, Point p, double ms, bool cancelled) {
        Finger* f = find(key);
        if (!f) return;
        const bool primary = primaryDown && key == primaryKey;
        f->cur = p;
        const Mode m = mode;
        switch (m) {
        case Mode::Pressed:
            if (!primary) break;
            cancelLongPress();
            if (cancelled) {
                Access::cancelPress(win);
            } else {
                Access::pointerUp(win, p, MouseButton::Left, mods.keys);
                lastTapMs = ms;
                lastTapAt = p;
            }
            sys::setButtons(0);
            mode = Mode::Done;
            break;
        case Mode::Dragging:
        case Mode::Hold:
        case Mode::Held:
            if (!primary) break;
            if (cancelled) {
                Access::cancelPress(win);
            } else {
                Access::pointerMove(win, p, mods.keys);
                Access::pointerUp(win, p, MouseButton::Left, mods.keys);
            }
            sys::setButtons(0);
            mode = Mode::Done;
            break;
        case Mode::Panning:
            if (!primary) break;
            if (!cancelled) {
                pan(p, ms);
                startFling(panAt, ms);
            }
            mode = Mode::Done;
            break;
        case Mode::Swiping:
            if (!primary) break;
            samples.push_back({ms, axisPos(p)});
            offerSwipe(cancelled ? Window::TouchSwipe::Phase::Cancel : Window::TouchSwipe::Phase::End, f->start, p,
                       static_cast<float>(velocity(ms)));
            mode = Mode::Done;
            break;
        case Mode::Two: {
            // The first of the two fingers to lift ends the gesture: a quick tap = right click at the centroid.
            Point c{0, 0};
            for (const auto& g : fingers) {
                c.x += g.cur.x;
                c.y += g.cur.y;
            }
            c.x /= static_cast<float>(fingers.size());
            c.y /= static_cast<float>(fingers.size());
            mode = Mode::Done;
            if (!cancelled && fingers.size() == 2 && ms - fingers[0].startMs <= kTwoFingerTapMs) rightClick(c, mods.keys);
            break;
        }
        default: break;
        }
        if (primary) primaryDown = false;
        fingers.erase(std::remove_if(fingers.begin(), fingers.end(), [&](const Finger& g) { return g.key == key; }),
                      fingers.end());
        if (fingers.empty()) {
            mode = Mode::Idle;
            if (sentDown) {
                sentDown = false;
                Access::pointerLeave(win);   // a finger leaves no hover behind
            }
        }
    }

    // ---- swipe -----------------------------------------------------------------------------------------------------
    // Window::onTouchSwipe; false when nobody listens or it was not taken (Begin).
    bool offerSwipe(Window::TouchSwipe::Phase phase, Point start, Point at, float velocity) {
        if (!win.onTouchSwipe) return false;
        Window::TouchSwipe s;
        s.phase = phase;
        s.start = start;
        s.at = at;
        s.vertical = !horizontal;
        (horizontal ? s.velocityX : s.velocityY) = velocity;
        s.fromLeftEdge = start.x <= edge();
        s.unclaimed = unclaimed;
        bool taken = false;
        guarded("swipe", [&] { taken = win.onTouchSwipe(s); });
        Access::requestFrame(win);
        return taken;
    }

    // DIP/s along the locked axis over the last kVelocityWindowMs of samples. When the window spans under 8 ms (a late,
    // stalled frame delivered the last moves and the lift together) the samples before it stand in until it does: after
    // a real pause the last of them sits where the finger stopped, so the velocity is still 0.
    double velocity(double ms) const {
        if (samples.empty()) return 0;
        size_t first = samples.size();
        for (size_t i = 0; i < samples.size(); ++i)
            if (samples[i].ms >= ms - kVelocityWindowMs) {
                first = i;
                break;
            }
        if (first == samples.size()) return 0;
        while (first > 0 && samples.back().ms - samples[first].ms < 8) --first;
        const double dt = samples.back().ms - samples[first].ms;
        return dt < 1 ? 0 : (samples.back().pos - samples[first].pos) / dt * 1000.0;
    }

    // ---- fling -----------------------------------------------------------------------------------------------------
    void stopFling() { fling.active = false; }

    void startFling(Point at, double ms) {
        fling.active = false;
        // Velocity of the last ~100 ms of samples (a finger that rested before the lift does not fling).
        std::vector<Sample> s;
        for (const auto& x : samples)
            if (x.ms >= ms - kVelocityWindowMs) s.push_back(x);
        if (s.size() < 2) return;
        const double dt = s.back().ms - s.front().ms;
        if (dt < 1) return;
        double v = (s.back().pos - s.front().pos) / dt * 1000.0;
        if (std::abs(v) < kFlingStart) return;
        v = std::clamp(v, -kFlingMax, kFlingMax);
        fling.active = true;
        fling.horizontal = horizontal;
        fling.v = v;
        fling.lastMs = ms;
        fling.at = at;
        fling.keys = mods.keys;
        Access::requestFrame(win);
    }

    bool tick(double nowMs) {
        if (!fling.active) return false;
        double dt = nowMs - fling.lastMs;
        if (dt <= 0) {
            Access::requestFrame(win);
            return true;
        }
        dt = std::min(dt, 100.0);
        fling.lastMs = nowMs;
        // v(t) = v0 * kDecel^t (t in ms): the distance over dt is v0/1000 * (kDecel^dt - 1) / ln(kDecel).
        const double k = std::pow(kDecel, dt);
        const double moved = fling.v / 1000.0 * (k - 1.0) / std::log(kDecel);
        fling.v *= k;
        if (moved != 0) sendPixels(fling.at, static_cast<float>(moved), fling.horizontal, fling.keys);
        if (std::abs(fling.v) < kFlingStop) {
            fling.active = false;
            return false;
        }
        Access::requestFrame(win);
        return true;
    }

    // ---- indirect pointer ------------------------------------------------------------------------------------------
    void pointerBegan(uintptr_t key, Point p, MouseButton b, int clicks, const Mods& m) {
        stopFling();
        sys::noteInput(false);
        mods = m;
        reportMods(m);
        ptrDown = true;
        ptrKey = key;
        ptrButton = b;
        Access::pointerMove(win, p, m.keys);
        Access::pointerDown(win, p, b, clicks, m.keys, m.alt);
        sys::setButtons(1u << (b == MouseButton::Right ? 3 : (b == MouseButton::Middle ? 2 : 1)));
    }

    void pointerMoved(uintptr_t key, Point p, const Mods& m) {
        if (!ptrDown || key != ptrKey) return;
        reportMods(m);
        Access::pointerMove(win, p, m.keys);   // a drag move: the capturing widget gets it
    }

    void pointerEnded(uintptr_t key, Point p, const Mods& m, bool cancelled) {
        if (!ptrDown || key != ptrKey) return;
        ptrDown = false;
        reportMods(m);
        if (cancelled) Access::cancelPress(win);
        else Access::pointerUp(win, p, ptrButton, m.keys);
        sys::setButtons(0);
    }

    // ---- scroll (trackpad / wheel) ---------------------------------------------------------------------------------
    // dy / dx: how far the content is asked to move on screen (down / right = +) in notch units' pixels: the same sign as
    // a finger drag. GTK's wheel convention: wy = +dy (down = toward the start), wx = -dx.
    void scroll(Point p, float dy, float dx, const Mods& m) {
        if (dy == 0 && dx == 0) return;
        sys::noteInput(false);
        reportMods(m);
        stopFling();
        Access::wheel(win, p, static_cast<float>(dy / kPxPerNotch), static_cast<float>(-dx / kPxPerNotch), m.keys, false);
    }

    // ---- recognizers -----------------------------------------------------------------------------------------------
    void handleHover(UIHoverGestureRecognizer* r) {
        UIView* v = view;
        if (!v) return;
        switch (r.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged: {
            const Mods m = modsFrom(r.modifierFlags);
            reportMods(m);
            sys::noteInput(false);
            if (fingers.empty() && !ptrDown) Access::pointerMove(win, toDip([r locationInView:v]), m.keys);
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
            if (fingers.empty() && !ptrDown) Access::pointerLeave(win);
            break;
        default: break;
        }
    }

    void handleScroll(UIPanGestureRecognizer* r) {
        UIView* v = view;
        if (!v) return;
        if (r.state != UIGestureRecognizerStateBegan && r.state != UIGestureRecognizerStateChanged) return;
        const CGPoint t = [r translationInView:v];
        [r setTranslation:CGPointZero inView:v];
        scroll(toDip([r locationInView:v]), static_cast<float>(t.y), static_cast<float>(t.x), modsFrom(r.modifierFlags));
    }

    void install() {
        UIView* v = view;
        if (installed || !v) return;
        installed = true;
        Impl* self = this;

        hoverTarget = [STTouchTarget new];
        hoverTarget.handler = ^(UIGestureRecognizer* r) {
            guarded("hover", [&] { self->handleHover(static_cast<UIHoverGestureRecognizer*>(r)); });
        };
        hover = [[UIHoverGestureRecognizer alloc] initWithTarget:hoverTarget action:@selector(fire:)];
        hover.cancelsTouchesInView = NO;
        [v addGestureRecognizer:hover];

        scrollTarget = [STTouchTarget new];
        scrollTarget.handler = ^(UIGestureRecognizer* r) {
            guarded("scroll", [&] { self->handleScroll(static_cast<UIPanGestureRecognizer*>(r)); });
        };
        scrollPan = [[UIPanGestureRecognizer alloc] initWithTarget:scrollTarget action:@selector(fire:)];
        scrollPan.allowedScrollTypesMask = UIScrollTypeMaskAll;   // trackpad two-finger scroll and the mouse wheel
        scrollPan.allowedTouchTypes = @[];                         // scroll events only: touches go to touchesBegan:
        scrollPan.cancelsTouchesInView = NO;
        scrollPan.delaysTouchesBegan = NO;
        scrollPan.delaysTouchesEnded = NO;
        [v addGestureRecognizer:scrollPan];
    }
};

std::unordered_map<const TouchController*, std::unique_ptr<Impl>>& impls() {
    static std::unordered_map<const TouchController*, std::unique_ptr<Impl>> m;
    return m;
}

Impl* implOf(const TouchController* c) {
    auto& m = impls();
    auto it = m.find(c);
    return it == m.end() ? nullptr : it->second.get();
}

uintptr_t keyOf(UITouch* t) { return reinterpret_cast<uintptr_t>((__bridge void*)t); }

bool isPointer(UITouch* t) { return t.type == UITouchTypeIndirectPointer; }

// Apple TV remotes (UITouchTypeIndirect) and the like: not ours.
bool isFinger(UITouch* t) { return t.type == UITouchTypeDirect || t.type == UITouchTypePencil; }

MouseButton pointerButton(UIEvent* e) {
    return (e.buttonMask & UIEventButtonMaskSecondary) ? MouseButton::Right : MouseButton::Left;
}

}   // namespace

TouchController::TouchController(Window& window, UIView* view) {
    guarded("init", [&] {
        impls()[this] = std::make_unique<Impl>(window, view);
        view.multipleTouchEnabled = YES;   // two-finger taps
    });
}

TouchController::~TouchController() {
    guarded("destroy", [&] { impls().erase(this); });
}

void TouchController::installRecognizers() {
    if (Impl* s = implOf(this)) guarded("install", [&] { s->install(); });
}

void TouchController::touchesBegan(NSSet<UITouch*>* touches, UIEvent* event) {
    Impl* s = implOf(this);
    if (!s) return;
    guarded("touchesBegan", [&] {
        UIView* v = s->view;
        if (!v) return;
        const Mods m = modsFrom(event.modifierFlags);
        const double ms = frame::realNow();
        for (UITouch* t in touches) {
            const Point p = s->toDip([t preciseLocationInView:v]);
            const int taps = static_cast<int>(t.tapCount);
            if (isPointer(t)) s->pointerBegan(keyOf(t), p, pointerButton(event), taps >= 2 ? 2 : 1, m);
            else if (isFinger(t)) s->fingerBegan(keyOf(t), p, ms, taps, m);
        }
    });
}

void TouchController::touchesMoved(NSSet<UITouch*>* touches, UIEvent* event) {
    Impl* s = implOf(this);
    if (!s) return;
    guarded("touchesMoved", [&] {
        UIView* v = s->view;
        if (!v) return;
        const Mods m = modsFrom(event.modifierFlags);
        const double ms = frame::realNow();
        for (UITouch* t in touches) {
            const Point p = s->toDip([t preciseLocationInView:v]);
            if (isPointer(t)) s->pointerMoved(keyOf(t), p, m);
            else if (isFinger(t)) s->fingerMoved(keyOf(t), p, ms);
        }
    });
}

void TouchController::touchesEnded(NSSet<UITouch*>* touches, UIEvent* event) {
    Impl* s = implOf(this);
    if (!s) return;
    guarded("touchesEnded", [&] {
        UIView* v = s->view;
        if (!v) return;
        const Mods m = modsFrom(event.modifierFlags);
        const double ms = frame::realNow();
        for (UITouch* t in touches) {
            const Point p = s->toDip([t preciseLocationInView:v]);
            if (isPointer(t)) s->pointerEnded(keyOf(t), p, m, false);
            else if (isFinger(t)) s->fingerEnded(keyOf(t), p, ms, false);
        }
    });
}

void TouchController::touchesCancelled(NSSet<UITouch*>* touches, UIEvent* event) {
    Impl* s = implOf(this);
    if (!s) return;
    guarded("touchesCancelled", [&] {
        UIView* v = s->view;
        if (!v) return;
        const Mods m = event ? modsFrom(event.modifierFlags) : Mods{};
        const double ms = frame::realNow();
        for (UITouch* t in touches) {
            const Point p = s->toDip([t preciseLocationInView:v]);
            if (isPointer(t)) s->pointerEnded(keyOf(t), p, m, true);
            else if (isFinger(t)) s->fingerEnded(keyOf(t), p, ms, true);
        }
    });
}

bool TouchController::tick(double nowMs) {
    Impl* s = implOf(this);
    if (!s) return false;
    bool more = false;
    guarded("tick", [&] { more = s->tick(nowMs); });
    return more;
}

// Synthetic input: the same Impl paths as real touches. Fingers are keyed by id + 1 (a UITouch pointer is never that small).
void TouchController::inject(TouchPhase phase, Point p, double nowMs, int id) {
    Impl* s = implOf(this);
    if (!s) return;
    guarded("inject", [&] {
        const uintptr_t key = static_cast<uintptr_t>(id) + 1;
        const Mods m;
        switch (phase) {
        case TouchPhase::Began: {
            // UITouch.tapCount for a script: a second tap close to the first in time and place.
            int taps = 1;
            if (nowMs - s->lastTapMs <= kDoubleTapMs && dist(p, s->lastTapAt) <= 2 * s->slop()) {
                taps = 2;
                s->lastTapMs = -1e12;
            }
            s->fingerBegan(key, p, nowMs, taps, m);
            break;
        }
        case TouchPhase::Moved: s->fingerMoved(key, p, nowMs); break;
        case TouchPhase::Ended: s->fingerEnded(key, p, nowMs, false); break;
        case TouchPhase::Cancelled: s->fingerEnded(key, p, nowMs, true); break;
        }
    });
}

void TouchController::injectTwoFingerTap(Point p, double nowMs) {
    (void)nowMs;
    Impl* s = implOf(this);
    if (!s) return;
    guarded("injectTwoFingerTap", [&] {
        s->stopFling();
        sys::noteInput(true);
        s->rightClick(p, 0);
        Access::pointerLeave(s->win);
    });
}

void TouchController::injectScroll(Point p, float dyDip, float dxDip, double nowMs) {
    (void)nowMs;
    Impl* s = implOf(this);
    if (!s) return;
    guarded("injectScroll", [&] { s->scroll(p, dyDip, dxDip, Mods{}); });
}

}   // namespace st::ui::uikit

#endif
