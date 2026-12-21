// SHADETUBE_TOUCH_DEMO (TouchDemo_ios.h): scripted touches for CI screenshots and checks on iPadOS.
#include "app/TouchDemo_ios.h"

#include "app/LocalLibrary.h"
#include "app/NetworkWatch.h"
#include "app/ShareCard.h"
#include "app/SystemOpen.h"

#include "core/Log.h"
#include "core/Settings.h"
#include "core/Utf.h"
#include "ui/Anim.h"
#include "ui/Widget.h"
#include "ui/Window.h"
#include "ui/WindowUikit.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include <glib.h>

#include <cxxabi.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <memory>
#include <sstream>
#include <string>
#include <typeinfo>
#include <vector>

namespace st::app::touchdemo {

namespace {

using gfx::Point;
using gfx::Rect;
using ui::Widget;
using ui::uikit::TouchPhase;

struct Step {
    int delayMs = 0;
    std::string text;
};

struct State {
    ui::Window* window = nullptr;
    std::function<void(const std::string&)> route;
    std::vector<Step> steps;
    size_t next = 0;
    // A pan or a drag in progress: from, to, the start time, how long the move takes.
    Point from, to;
    double panStart = 0;
    double panMs = 300;
    bool hold = false;   // panhold: the finger stays down at the end (until "lift")
    bool down = false;   // a held finger is down
};

std::string className(const Widget* w) {
    if (!w) return "(none)";
    const char* raw = typeid(*w).name();
    int status = 0;
    std::unique_ptr<char, void (*)(void*)> d(abi::__cxa_demangle(raw, nullptr, nullptr, &status), std::free);
    return status == 0 && d ? std::string(d.get()) : std::string(raw);
}

// The window rect of a widget clipped to the window and to its ancestors' rects (scroll views clip their content).
Rect visiblePart(const Widget* w, const Rect& window) {
    Rect r = w->toWindow(w->rect());
    for (const Widget* p = w->parent(); p; p = p->parent()) r = r.intersect(p->toWindow(p->rect()));
    return r.intersect(window);
}

void collect(Widget* w, const std::string& name, const Rect& window, std::vector<Widget*>& out) {
    if (!w || !w->visible()) return;
    if (className(w).find(name) != std::string::npos) {
        const Rect v = visiblePart(w, window);
        if (v.w > 4 && v.h > 4) out.push_back(w);
    }
    for (const auto& c : w->children()) collect(c.get(), name, window, out);
}

ui::uikit::TouchController* touch(State& s) { return s.window ? ui::uikit::Access::touch(*s.window) : nullptr; }

void inject(State& s, TouchPhase ph, Point p, double atMs = -1) {
    if (auto* t = touch(s)) t->inject(ph, p, atMs >= 0 ? atMs : ui::frame::realNow());
}

// The innermost shown widget of the root tree under p (overlays such as menus are not in it).
Widget* deepestAt(Widget* w, Point p, const Rect& window) {
    if (!w || !w->visible() || !visiblePart(w, window).contains(p)) return nullptr;
    const auto& kids = w->children();
    for (auto it = kids.rbegin(); it != kids.rend(); ++it) {
        if (Widget* hit = deepestAt(it->get(), p, window)) return hit;
    }
    return w;
}

void report(State& s, const std::string& step, Point p) {
    Widget* hit = s.window ? deepestAt(s.window->root(), p, s.window->clientRect()) : nullptr;
    std::printf("touch demo: %s at (%.0f, %.0f) -> %s\n", step.c_str(), p.x, p.y, className(hit).c_str());
    std::fflush(stdout);
}

void runNext(State* s);

gboolean panTick(gpointer data) {
    auto* s = static_cast<State*>(data);
    const double t = std::min(1.0, (ui::frame::realNow() - s->panStart) / s->panMs);
    const Point p{s->from.x + static_cast<float>((s->to.x - s->from.x) * t), s->from.y + static_cast<float>((s->to.y - s->from.y) * t)};
    if (t < 1.0) {
        inject(*s, TouchPhase::Moved, p);
        return G_SOURCE_CONTINUE;
    }
    // The finger reached `to` when the pan's time was up, however late this tick runs (a slow simulator frame): a
    // late timestamp would make the flick look slower than it was.
    const double endMs = s->panStart + s->panMs;
    inject(*s, TouchPhase::Moved, s->to, endMs);
    if (s->hold) {
        s->down = true;   // "lift" ends it: a screenshot of the gesture in the middle first
    } else {
        inject(*s, TouchPhase::Ended, s->to, endMs);
    }
    runNext(s);
    return G_SOURCE_REMOVE;
}

void perform(State& s, const std::string& text) {
    std::istringstream in(text);
    std::string verb;
    in >> verb;
    const Rect window = s.window->clientRect();
    if (verb == "tap" || verb == "hold") {
        Point p;
        in >> p.x >> p.y;
        report(s, text, p);
        inject(s, TouchPhase::Began, p);
        const bool hold = verb == "hold";
        auto* sp = &s;
        struct Up { State* s; Point p; };
        g_timeout_add_full(G_PRIORITY_DEFAULT, hold ? 700 : 60, [](gpointer d) -> gboolean {
            std::unique_ptr<Up> u(static_cast<Up*>(d));
            inject(*u->s, TouchPhase::Ended, u->p);
            runNext(u->s);
            return G_SOURCE_REMOVE;
        }, new Up{sp, p}, nullptr);
        return;
    }
    if (verb == "tapw" || verb == "holdw") {
        std::string name;
        float dy = -1;
        in >> name >> dy;
        // Name#N: the Nth shown widget of that kind (1 = the first), in the tree's order.
        size_t nth = 1;
        if (const auto hash = name.find('#'); hash != std::string::npos) {
            nth = static_cast<size_t>(std::max(1, std::atoi(name.c_str() + hash + 1)));
            name.resize(hash);
        }
        std::vector<Widget*> found;
        collect(s.window->root(), name, window, found);
        if (found.size() >= nth && nth > 1) found.erase(found.begin(), found.begin() + static_cast<std::ptrdiff_t>(nth - 1));
        else if (nth > 1) found.clear();
        if (found.empty()) {
            std::printf("touch demo: %s: no shown widget named like that\n", text.c_str());
            std::fflush(stdout);
            runNext(&s);
            return;
        }
        const Rect v = visiblePart(found.front(), window);
        const Point p{v.cx(), dy >= 0 ? v.y + dy : v.cy()};
        perform(s, (verb == "holdw" ? "hold " : "tap ") + std::to_string(p.x) + " " + std::to_string(p.y));
        return;
    }
    // pan X1 Y1 X2 Y2: 300 ms from one point to the other, then the finger lifts. panhold: the same, the finger stays
    // down (still) until "lift".
    if (verb == "pan" || verb == "panhold") {
        in >> s.from.x >> s.from.y >> s.to.x >> s.to.y;
        report(s, text, s.from);
        inject(s, TouchPhase::Began, s.from);
        s.hold = verb == "panhold";
        s.panStart = ui::frame::realNow();
        s.panMs = 300;
        g_timeout_add(16, &panTick, &s);
        return;
    }
    if (verb == "lift") {
        report(s, text, s.to);
        if (s.down) inject(s, TouchPhase::Ended, s.to);
        s.down = s.hold = false;
        runNext(&s);
        return;
    }
    // A long press, then a move (an in-app drag, P9.3): the finger rests 700 ms, moves for 600 ms and lifts.
    if (verb == "drag") {
        in >> s.from.x >> s.from.y >> s.to.x >> s.to.y;
        report(s, text, s.from);
        inject(s, TouchPhase::Began, s.from);
        g_timeout_add_full(G_PRIORITY_DEFAULT, 700, [](gpointer d) -> gboolean {
            auto* st = static_cast<State*>(d);
            st->panStart = ui::frame::realNow();
            st->panMs = 600;
            g_timeout_add(16, &panTick, st);
            return G_SOURCE_REMOVE;
        }, &s, nullptr);
        return;
    }
    // dragw FROM DY TO: from the widget FROM (its middle, DY below its top) to the middle of the widget TO.
    if (verb == "dragw") {
        std::string fromName, toName;
        float dy = 0;
        in >> fromName >> dy >> toName;
        std::vector<Widget*> a, b;
        collect(s.window->root(), fromName, window, a);
        collect(s.window->root(), toName, window, b);
        if (a.empty() || b.empty()) {
            std::printf("touch demo: %s: no shown widget named like that\n", text.c_str());
            std::fflush(stdout);
            runNext(&s);
            return;
        }
        const Rect va = visiblePart(a.front(), window), vb = visiblePart(b.back(), window);
        report(s, "drag to " + className(b.back()), {vb.cx(), vb.cy()});
        perform(s, "drag " + std::to_string(va.cx()) + " " + std::to_string(va.y + dy) + " " + std::to_string(vb.cx()) +
                       " " + std::to_string(vb.cy()));
        return;
    }
    // dropwav X Y: a 3 s tone written as "Electra drop test.wav" and dropped at (X, Y) as a file from another app would
    // be (uikit::dropFiles: the same copy into the app's folder and Window::onFilesDropped as a real drop).
    if (verb == "dropwav") {
        Point p;
        in >> p.x >> p.y;
        report(s, text, p);
        NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"Electra drop test.wav"];
        const uint32_t rate = 22050, n = rate * 3;
        std::vector<uint8_t> wav(44 + n * 2);
        auto put32 = [&](size_t at, uint32_t v) { for (int k = 0; k < 4; ++k) wav[at + k] = static_cast<uint8_t>(v >> (8 * k)); };
        auto put16 = [&](size_t at, uint16_t v) { wav[at] = static_cast<uint8_t>(v); wav[at + 1] = static_cast<uint8_t>(v >> 8); };
        std::memcpy(wav.data(), "RIFF", 4);
        put32(4, 36 + n * 2);
        std::memcpy(wav.data() + 8, "WAVEfmt ", 8);
        put32(16, 16);
        put16(20, 1);   // PCM
        put16(22, 1);   // mono
        put32(24, rate);
        put32(28, rate * 2);
        put16(32, 2);
        put16(34, 16);
        std::memcpy(wav.data() + 36, "data", 4);
        put32(40, n * 2);
        for (uint32_t i = 0; i < n; ++i)
            put16(44 + i * 2, static_cast<uint16_t>(static_cast<int16_t>(8000 * std::sin(2 * 3.14159265 * 440 * i / rate))));
        const bool ok = [[NSData dataWithBytes:wav.data() length:wav.size()] writeToFile:path atomically:YES];
        std::printf("touch demo: dropwav wrote %s %s\n", path.UTF8String, ok ? "ok" : "failed");
        std::fflush(stdout);
        if (ok) ui::uikit::dropFiles(*s.window, {toWide(path.UTF8String)}, p);
        runNext(&s);
        return;
    }
    // sharecard: a 360 x 640 unit card (a gradient and the mark) saved as "Electra share test" the way the lyrics and
    // year-in-review cards are (share::exportCard, Action::Save: Documents/Exports, then the share sheet, P10.1).
    if (verb == "sharecard") {
        std::printf("touch demo: sharecard\n");
        std::fflush(stdout);
        share::exportCard(
            [](gfx::Canvas& c, const Rect& r, share::CardContext& cx) {
                const share::Palette pal = share::fallbackPalette();
                share::fillGradient3(c, r, {r.x, r.y}, {r.right(), r.bottom()}, share::deepen(pal.vivid, 0.30f),
                                     share::deepen(pal.second, 0.19f), pal.deep);
                const float unit = r.w / share::kShortEdgeUnits;
                share::drawMark(c, cx, {r.x + 32 * unit, r.y + r.h / 2}, 40 * unit, share::onColorInk(pal.vivid).fg,
                                share::lift(pal.vivid));
            },
            360.f, 640.f, share::Action::Save, L"Electra share test");
        runNext(&s);
        return;
    }
    // presented: the class of the view controller presented over the app (the share sheet: UIActivityViewController).
    // dismiss: closes it.
    if (verb == "presented" || verb == "dismiss") {
        UIViewController* top = nil;
        for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindow* w = static_cast<UIWindowScene*>(scene).keyWindow ?: static_cast<UIWindowScene*>(scene).windows.firstObject;
            if (w.rootViewController) top = w.rootViewController;
            break;
        }
        UIViewController* shown = top.presentedViewController;
        std::printf("touch demo: %s %s\n", verb.c_str(), shown ? NSStringFromClass([shown class]).UTF8String : "nothing");
        std::fflush(stdout);
        if (verb == "dismiss" && shown) [top dismissViewControllerAnimated:NO completion:nil];
        runNext(&s);
        return;
    }
    // openurl URL: sysopen::url (Safari for a web page).
    if (verb == "openurl") {
        std::string url;
        std::getline(in >> std::ws, url);
        std::printf("touch demo: openurl %s\n", url.c_str());
        std::fflush(stdout);
        sysopen::url(std::string_view(url));
        runNext(&s);
        return;
    }
    // netpath [A E C]: the path NetworkWatch saw last; with flags, a made-up one first (it reaches the watcher's queue
    // asynchronously, so the line after it may still show the old path: a later "netpath" shows the new one).
    if (verb == "netpath") {
        int a = -1, e = 0, c = 0;
        if (in >> a >> e >> c) {
            std::printf("touch demo: netpath simulate available=%d expensive=%d constrained=%d\n", a, e, c);
            NetworkWatch::simulatePath(a != 0, e != 0, c != 0);
        } else {
            std::printf("touch demo: netpath %s\n", NetworkWatch::describePath().c_str());
        }
        std::fflush(stdout);
        runNext(&s);
        return;
    }
    // localfiles: "Yerel dosyalar" as the library has it: the listed folders, then the tracks' files (P10.3).
    if (verb == "localfiles") {
        const auto& lib = LocalLibrary::get();
        std::printf("touch demo: localfiles loaded=%d scanning=%d tracks=%zu\n", lib.loaded() ? 1 : 0, lib.scanning() ? 1 : 0,
                    lib.tracks().size());
        for (const auto& f : Settings::get().localFolders) std::printf("touch demo: localfiles folder %s\n", f.c_str());
        size_t n = 0;
        for (const auto& t : lib.tracks()) {
            if (++n > 20) break;
            std::printf("touch demo: localfiles file %s\n", toUtf8(lib.pathFor(t.id)).c_str());
        }
        std::fflush(stdout);
        runNext(&s);
        return;
    }
    if (verb == "tree") {
        std::string name;
        in >> name;
        std::vector<Widget*> found;
        collect(s.window->root(), name, window, found);
        for (Widget* o : ui::uikit::Access::overlays(*s.window)) collect(o, name, window, found);
        std::printf("touch demo: tree %s: %zu shown\n", name.c_str(), found.size());
        for (Widget* w : found) {
            const Rect r = w->toWindow(w->rect()), v = visiblePart(w, window);
            std::printf("touch demo: tree %s rect (%.0f, %.0f, %.0f x %.0f) visible (%.0f, %.0f, %.0f x %.0f)\n",
                        className(w).c_str(), r.x, r.y, r.w, r.h, v.x, v.y, v.w, v.h);
        }
        std::fflush(stdout);
        runNext(&s);
        return;
    }
    if (verb == "route") {
        std::string spec;
        std::getline(in >> std::ws, spec);
        std::printf("touch demo: route %s\n", spec.c_str());
        std::fflush(stdout);
        if (s.route) s.route(spec);
        runNext(&s);
        return;
    }
    if (verb == "shot") {
        std::string path;
        std::getline(in >> std::ws, path);
        const bool ok = s.window->renderToPng(toWide(path));
        std::printf("touch demo: shot %s %s\n", path.c_str(), ok ? "ok" : "failed");
        std::fflush(stdout);
        runNext(&s);
        return;
    }
    std::printf("touch demo: unknown step \"%s\"\n", text.c_str());
    std::fflush(stdout);
    runNext(&s);
}

void runNext(State* s) {
    if (s->next >= s->steps.size()) {
        std::printf("touch demo: done\n");
        std::fflush(stdout);
        return;
    }
    const Step step = s->steps[s->next++];
    struct Go { State* s; std::string text; };
    g_timeout_add_full(G_PRIORITY_DEFAULT, static_cast<guint>(std::max(0, step.delayMs)), [](gpointer d) -> gboolean {
        std::unique_ptr<Go> g(static_cast<Go*>(d));
        try {
            perform(*g->s, g->text);
        } catch (const std::exception& e) {
            ST_LOG_ERROR("app", "touch demo step failed: {}", e.what());
            runNext(g->s);
        }
        return G_SOURCE_REMOVE;
    }, new Go{s, step.text}, nullptr);
}

} // namespace

void schedule(ui::Window& window, std::function<void(const std::string&)> route) {
    const char* spec = std::getenv("SHADETUBE_TOUCH_DEMO");
    if (!spec || !*spec) return;
    auto* s = new State;   // lives as long as the app (the main window never closes on iOS)
    s->window = &window;
    s->route = std::move(route);
    std::string all(spec), item;
    std::istringstream in(all);
    while (std::getline(in, item, ';')) {
        const size_t colon = item.find(':');
        if (colon == std::string::npos) continue;
        s->steps.push_back({std::atoi(item.substr(0, colon).c_str()), item.substr(colon + 1)});
    }
    std::printf("touch demo: %zu steps\n", s->steps.size());
    std::fflush(stdout);
    runNext(s);
}

} // namespace st::app::touchdemo
