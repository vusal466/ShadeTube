// The running instance's side of app/Instance.h on iPadOS: an iPad app is always the only instance (the system starts one
// process per app), so there is nothing to give up on exit and no bus name. What reaches the process from outside arrives
// through the UIKit scene delegate (main_ios.mm / AppLifecycle_ios.mm), which calls deliverActivate / deliverOpenLink /
// deliverCommand on the main thread:
//   - scene:openURLContexts: (an electra: / shadetube: / Spotify / YouTube link)  -> deliverOpenLink(url)
//   - a Home Screen quick action or a shortcut command                            -> deliverCommand(name)
//   - the scene becoming active again                                             -> deliverActivate()
// Requests are queued (up to 16) until App has set its handlers: a link that launched the app arrives before App exists.
#if defined(ST_IOS) && ST_IOS
#include "app/Instance.h"

#include "core/Dispatcher.h"

#include <cstdlib>
#include <deque>

namespace st::app::instance {

namespace {

struct Pending {
    enum class Kind { Activate, OpenLink, Command } kind;
    std::wstring arg;
};

struct State {
    Handlers handlers;
    bool set = false;
    bool exiting = false;
    std::deque<Pending> queue;   // before App's handlers exist
};
State& state() {
    static State s;
    return s;
}

void deliver(Pending p) {
    auto& s = state();
    if (s.exiting) return;
    if (!s.set) {
        if (s.queue.size() < 16) s.queue.push_back(std::move(p));
        return;
    }
    // Outside the UIKit callback (the handlers may open windows and dialogs).
    Dispatcher::post([p = std::move(p)] {
        auto& st = state();
        if (!st.set || st.exiting) return;
        switch (p.kind) {
        case Pending::Kind::Activate:
            if (st.handlers.activate) st.handlers.activate();
            break;
        case Pending::Kind::OpenLink:
            if (st.handlers.openLink) st.handlers.openLink(p.arg);
            break;
        case Pending::Kind::Command:
            if (st.handlers.command) st.handlers.command(p.arg);
            break;
        }
    });
}

} // namespace

std::string appId() {
    const char* v = std::getenv("SHADETUBE_APP_ID");
    if (v && *v) return v;
    return kDefaultAppId;
}

void setHandlers(Handlers h) {
    auto& s = state();
    s.handlers = std::move(h);
    s.set = true;
    auto queued = std::move(s.queue);
    s.queue.clear();
    for (auto& p : queued) deliver(std::move(p));
}

void clearHandlers() {
    auto& s = state();
    s.handlers = {};
    s.set = false;
}

void deliverActivate() { deliver({Pending::Kind::Activate, {}}); }
void deliverOpenLink(std::wstring link) { deliver({Pending::Kind::OpenLink, std::move(link)}); }
void deliverCommand(std::wstring command) { deliver({Pending::Kind::Command, std::move(command)}); }

// Nothing to give up: no later launch can talk to this process.
void beginExit() { state().exiting = true; }

bool exiting() { return state().exiting; }

} // namespace st::app::instance
#endif
