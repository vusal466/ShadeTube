// SHADETUBE_TOUCH_DEMO (TouchDemo_ios.h): scripted touches for CI screenshots and checks on iPadOS.
#include "app/TouchDemo_ios.h"

#include "core/Log.h"
#include "core/Utf.h"
#include "ui/Anim.h"
#include "ui/Widget.h"
#include "ui/Window.h"
#include "ui/WindowUikit.h"

#include <glib.h>

#include <cxxabi.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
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
    // A pan in progress: from, to, the start time.
    Point from, to;
    double panStart = 0;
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

void inject(State& s, TouchPhase ph, Point p) {
    if (auto* t = touch(s)) t->inject(ph, p, ui::frame::realNow());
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
    const double t = std::min(1.0, (ui::frame::realNow() - s->panStart) / 300.0);
    const Point p{s->from.x + static_cast<float>((s->to.x - s->from.x) * t), s->from.y + static_cast<float>((s->to.y - s->from.y) * t)};
    if (t < 1.0) {
        inject(*s, TouchPhase::Moved, p);
        return G_SOURCE_CONTINUE;
    }
    inject(*s, TouchPhase::Moved, s->to);
    inject(*s, TouchPhase::Ended, s->to);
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
    if (verb == "tapw") {
        std::string name;
        float dy = -1;
        in >> name >> dy;
        std::vector<Widget*> found;
        collect(s.window->root(), name, window, found);
        if (found.empty()) {
            std::printf("touch demo: %s: no shown widget named like that\n", text.c_str());
            std::fflush(stdout);
            runNext(&s);
            return;
        }
        const Rect v = visiblePart(found.front(), window);
        const Point p{v.cx(), dy >= 0 ? v.y + dy : v.cy()};
        perform(s, "tap " + std::to_string(p.x) + " " + std::to_string(p.y));
        return;
    }
    if (verb == "pan") {
        in >> s.from.x >> s.from.y >> s.to.x >> s.to.y;
        report(s, text, s.from);
        inject(s, TouchPhase::Began, s.from);
        s.panStart = ui::frame::realNow();
        g_timeout_add(16, &panTick, &s);
        return;
    }
    if (verb == "tree") {
        std::string name;
        in >> name;
        std::vector<Widget*> found;
        collect(s.window->root(), name, window, found);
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
