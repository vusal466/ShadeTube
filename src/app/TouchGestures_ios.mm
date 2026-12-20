// iPadOS swipe gestures (TouchGestures_ios.h), on Window::onTouchSwipe (uikit::TouchController offers every one-finger
// pan that turns out horizontal before it scrolls anything):
//
//   back       a swipe to the right that starts at the window's left edge (32 pt; from there a pan up to ~60 degrees off
//              the horizontal counts, Touch_uikit.mm): a chevron in a disc follows the finger
//              (BackHint); past kBackDistance (a light haptic marks it) or flicked, the lift goes back: Now Playing
//              closes, else the router's Back. A short / slow swipe changes nothing. On a page (not the sidebar, not Now
//              Playing) a swipe to the right from anywhere does the same once its first move scrolled nothing under the
//              finger (TouchSwipe::unclaimed): in landscape the window's edge is the sidebar's, so a thumb on a playlist
//              swipes there. A shelf of cards keeps its own sideways pan (HomeWidgets.cpp).
//   sidebar    wide window: a swipe on the sidebar resizes it under the finger like its edge (Shell::dragSidebar: narrower
//              than 150 DIPs snaps into the rail, from the rail past 160 DIPs it expands); a flick to the left collapses,
//              to the right expands. Narrow window (portrait): the rail stays; a swipe to the right on it opens the full
//              sidebar over the page (Shell::setSidebarPeek), a swipe to the left (anywhere) closes it.
//   player     vertical: a swipe up on the player bar pulls Now Playing up out of it (the sheet follows the finger); a
//              swipe down on Now Playing, outside its tabs' column (lyrics / queue / about scroll there), pulls it back
//              down into the bar. Past kSheetCommit of the window's height or flicked (kSheetFlick) it settles that way,
//              else it goes back.
//
// Every other pan (a shelf of cards, a page scrolling, a slider: those take their own touchDrag) is left as before.
#if defined(ST_IOS) && ST_IOS
#include "app/TouchGestures_ios.h"

#include "app/AppContext.h"
#include "app/NowPlaying.h"
#include "app/Router.h"
#include "app/Shell.h"
#include "core/Log.h"
#include "gfx/Canvas.h"
#include "gfx/Theme.h"
#include "ui/Anim.h"
#include "ui/Widget.h"
#include "ui/Window.h"

#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>

namespace st::app::gestures {

namespace {

using gfx::Canvas;
using gfx::colors;
using gfx::Point;
using gfx::Rect;
using Phase = ui::Window::TouchSwipe::Phase;

constexpr float kBackDistance = 110;   // DIPs of travel that commit the back swipe
constexpr float kBackFlick = 500;      // DIP/s: a quick flick commits a shorter one (past kBackMinFlick)
constexpr float kBackMinFlick = 30;
constexpr float kSideFlick = 400;      // DIP/s: a flick collapses / expands the sidebar
constexpr float kPeekDistance = 40;    // DIPs that open / close the peeking sidebar
constexpr float kSheetCommit = 0.3f;   // of the window's height: a Now Playing swipe past it opens / closes
constexpr float kSheetFlick = 700;     // DIP/s: a flick that way settles it whatever the distance

// The back swipe's feedback: a disc with a chevron sliding in from the left edge at the finger's height; it turns to the
// accent once the lift would go back.
class BackHint : public ui::Widget {
public:
    BackHint() {
        hitTestVisible = false;
        setVisible(false);
    }
    void track(float progress, float y) {
        progress_ = std::clamp(progress, 0.f, 1.2f);
        y_ = y;
        if (!visible()) setVisible(true);
        invalidate();
    }
    void hide() {
        if (!visible()) return;
        setVisible(false);
        invalidate();
    }
    void paint(Canvas& c) override {
        const float p = std::min(progress_, 1.f);
        const float eased = 1.f - (1.f - p) * (1.f - p);
        const float r = 22;
        const Point center{rect().x - r + (r + 18) * eased + 8 * std::max(0.f, progress_ - 1.f), y_};
        const bool armed = progress_ >= 1.f;
        const float a = std::min(1.f, p * 1.6f);
        c.shadow({center.x - r, center.y - r, 2 * r, 2 * r}, r, 16, 4, colors().shadowCard.withAlpha(colors().shadowCard.a * a));
        c.fillCircle(center, r, (armed ? gfx::accent().base : colors().bgElevated).withAlpha(a));
        const gfx::Color ink = armed ? gfx::accent().onAccent : colors().fgPrimary;
        c.icon("chevron-left", {center.x - 10, center.y - 10, 20, 20}, ink.withAlpha(a));
    }

private:
    float progress_ = 0, y_ = 0;
};

enum class Kind { None, Back, Resize, Peek, SheetUp, SheetDown };

struct State {
    Shell* shell = nullptr;
    BackHint* hint = nullptr;
    Kind kind = Kind::None;
    float startW = 0;
    float sheetH = 1;   // the window's height when a Now Playing swipe began
    bool armed = false;
    bool fromPage = false;   // the back swipe began on the page (TouchSwipe::unclaimed), not at the window's edge
};

State& state() {
    static State s;
    return s;
}

void haptic() {
    UIImpactFeedbackGenerator* h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [h impactOccurred];
}

bool canGoBack(Shell& sh) { return sh.nowPlaying() || (ctx().router && ctx().router->canBack()); }

void goBack(Shell& sh) {
    if (sh.nowPlaying()) {
        ST_LOG_INFO("ui", "swipe: back (Now Playing closed)");
        sh.setNowPlaying(false);
    } else if (ctx().router && ctx().router->canBack()) {
        ST_LOG_INFO("ui", "swipe: back");
        ctx().router->back();
    }
}

bool hasTrack() { return ctx().player && ctx().player->current(); }

// A vertical swipe: Now Playing pulled up out of the player bar, or down into it.
bool beginSheet(const ui::Window::TouchSwipe& s, Shell& sh) {
    auto& g = state();
    const float dy = s.at.y - s.start.y;
    if (sh.sidebarPeek()) return false;
    if (sh.nowPlaying()) {
        if (dy <= 0 || sh.nowPlayingView()->tabsRect().contains(s.start)) return false;
        g.kind = Kind::SheetDown;
    } else {
        if (dy >= 0 || !hasTrack() || !sh.playerBar()->visible() || !sh.playerBar()->rect().contains(s.start)) return false;
        g.kind = Kind::SheetUp;
    }
    g.sheetH = std::max(1.f, sh.rect().h);
    sh.beginNowPlayingDrag();
    return true;
}

bool onSwipe(const ui::Window::TouchSwipe& s) {
    auto& g = state();
    if (!g.shell) return false;
    Shell& sh = *g.shell;
    const float dx = s.at.x - s.start.x;
    const float dy = s.at.y - s.start.y;
    if (s.phase == Phase::Begin && s.vertical) {
        g.kind = Kind::None;
        if (sh.connectMode()) return false;
        return beginSheet(s, sh);
    }
    switch (s.phase) {
    case Phase::Begin: {
        g.kind = Kind::None;
        if (sh.connectMode()) return false;
        if (s.unclaimed) {   // a pan on the page that scrolled nothing sideways: only the back swipe takes it
            const bool onSidebar = sh.sidebar()->visible() && sh.sidebar()->rect().contains(s.start);
            if (dx <= 0 || sh.sidebarPeek() || sh.nowPlaying() || onSidebar || !canGoBack(sh)) return false;
            g.kind = Kind::Back;
            g.fromPage = true;
            g.armed = false;
            g.hint->setRect(sh.rect());
            g.hint->track(dx / kBackDistance, s.at.y);
            return true;
        }
        if (sh.sidebarPeek()) {   // the open peek: a swipe to the left anywhere closes it
            if (dx >= 0) return false;
            g.kind = Kind::Peek;
            return true;
        }
        if (s.fromLeftEdge && dx > 0 && canGoBack(sh)) {
            g.kind = Kind::Back;
            g.fromPage = false;
            g.armed = false;
            g.hint->setRect(sh.rect());
            g.hint->track(0, s.at.y);
            return true;
        }
        // Only the back swipe takes a pan the controller tilted toward it from the edge (more vertical than horizontal):
        // declined, it scrolls.
        if (std::abs(dy) > std::abs(dx)) return false;
        const bool onSidebar = !sh.nowPlaying() && sh.sidebar()->visible() && sh.sidebar()->rect().contains(s.start);
        if (!onSidebar) return false;
        if (sh.narrowLayout()) {
            if (dx <= 0) return false;
            g.kind = Kind::Peek;
            return true;
        }
        g.kind = Kind::Resize;
        g.startW = sh.sidebarWidth();
        sh.beginSidebarDrag();
        return true;
    }
    case Phase::Move:
        if (g.kind == Kind::Back) {
            const float progress = std::max(0.f, dx) / kBackDistance;
            if ((progress >= 1.f) != g.armed) {
                g.armed = progress >= 1.f;
                if (g.armed) haptic();
            }
            g.hint->track(progress, s.at.y);
        } else if (g.kind == Kind::Resize) {
            sh.dragSidebar(g.startW + dx);
        } else if (g.kind == Kind::SheetUp) {
            sh.dragNowPlaying(-dy / g.sheetH);
        } else if (g.kind == Kind::SheetDown) {
            sh.dragNowPlaying(1.f - dy / g.sheetH);
        }
        return true;
    case Phase::End:
    case Phase::Cancel: {
        const bool end = s.phase == Phase::End;
        switch (g.kind) {
        case Kind::Back:
            g.hint->hide();
            if (end && (dx >= kBackDistance || (s.velocityX > kBackFlick && dx > kBackMinFlick))) {
                if (g.fromPage) ST_LOG_INFO("ui", "swipe: back from the page ({:.0f} DIPs)", dx);
                goBack(sh);
            }
            break;
        case Kind::Resize:
            if (end && s.velocityX < -kSideFlick && !sh.sidebarCollapsed()) sh.setSidebarCollapsed(true);
            else if (end && s.velocityX > kSideFlick && sh.sidebarCollapsed()) sh.setSidebarCollapsed(false);
            sh.saveSidebar();
            ST_LOG_INFO("ui", "swipe: sidebar {} ({:.0f} DIPs)", sh.sidebarCollapsed() ? "collapsed" : "expanded",
                        g.startW + dx);
            break;
        case Kind::Peek:
            if (end && !sh.sidebarPeek() && (dx > kPeekDistance || s.velocityX > kSideFlick)) {
                sh.setSidebarPeek(true);   // Shell logs it
            } else if (end && sh.sidebarPeek() && (dx < -kPeekDistance || s.velocityX < -kSideFlick)) {
                sh.setSidebarPeek(false);
            }
            break;
        case Kind::SheetUp: {
            const bool open = end && hasTrack() && (-dy > kSheetCommit * g.sheetH || s.velocityY < -kSheetFlick) &&
                              s.velocityY < kSheetFlick;
            sh.endNowPlayingDrag(open);
            ST_LOG_INFO("ui", "swipe: Now Playing {} ({:.0f} DIPs up, {:.0f} DIP/s)", open ? "opened" : "stays closed", -dy, -s.velocityY);
            break;
        }
        case Kind::SheetDown: {
            const bool close = end && (dy > kSheetCommit * g.sheetH || s.velocityY > kSheetFlick) && s.velocityY > -kSheetFlick;
            sh.endNowPlayingDrag(!close);
            ST_LOG_INFO("ui", "swipe: Now Playing {} ({:.0f} DIPs down, {:.0f} DIP/s)", close ? "closed" : "stays open", dy, s.velocityY);
            break;
        }
        case Kind::None: break;
        }
        g.kind = Kind::None;
        return true;
    }
    }
    return false;
}

} // namespace

void install(ui::Window& window, Shell& shell) {
    auto& g = state();
    g.shell = &shell;
    g.hint = shell.add<BackHint>();   // the last child: painted over everything else of the shell
    window.onTouchSwipe = [](const ui::Window::TouchSwipe& s) { return onSwipe(s); };
}

} // namespace st::app::gestures
#endif
