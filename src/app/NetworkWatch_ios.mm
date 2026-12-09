// NetworkWatch on iPadOS (see NetworkWatch.h): Network.framework's nw_path_monitor. Its update handler runs on a serial
// queue of ours with the current path; the first call is the path at start (remembered, not reported). After that a
// usable path (nw_path_status_satisfied: Wi-Fi, cellular, wired...) that differs from the last one (it has just come
// back, or switched interface, or its cost changed) is the moment a waiting retry should go; a path that is not usable
// only clears the "was available" flag. Changes close together make one call (State::fire), which hops to the UI thread
// through st::Dispatcher. Every path also sets the process-wide "metered" answer (P10.2): cellular and a Personal
// Hotspot are expensive, Low Data Mode is constrained; download sync waits on either unless "syncOnMetered" is on.
#if defined(ST_IOS) && ST_IOS
#include "app/NetworkWatch.h"

#include "core/Dispatcher.h"
#include "core/Log.h"

#import <Network/Network.h>

#include <mutex>
#include <string>

namespace st::app {

namespace {

std::atomic<bool> gMetered{false};
std::mutex gMutex;                                     // guards the two below
std::string gDescription = "unknown";                 // the last path, as the touch demo prints it
std::weak_ptr<NetworkWatch::State> gCurrent;          // the app's watcher (one per process)

struct PathInfo {
    bool available = false;
    bool expensive = false;
    bool constrained = false;
    const char* interface = "none";

    bool operator==(const PathInfo&) const = default;

    std::string describe() const {
        std::string d = available ? "satisfied " : "unsatisfied ";
        d += interface;
        if (expensive) d += " expensive";
        if (constrained) d += " constrained";
        d += metered() ? ", metered" : ", not metered";
        return d;
    }
    bool metered() const { return available && (expensive || constrained); }
};

PathInfo readPath(nw_path_t path) {
    PathInfo p;
    p.available = nw_path_get_status(path) == nw_path_status_satisfied;
    p.expensive = nw_path_is_expensive(path);
    p.constrained = nw_path_is_constrained(path);
    if (nw_path_uses_interface_type(path, nw_interface_type_wifi)) p.interface = "wifi";
    else if (nw_path_uses_interface_type(path, nw_interface_type_cellular)) p.interface = "cellular";
    else if (nw_path_uses_interface_type(path, nw_interface_type_wired)) p.interface = "wired";
    else if (nw_path_uses_interface_type(path, nw_interface_type_loopback)) p.interface = "loopback";
    else if (nw_path_uses_interface_type(path, nw_interface_type_other)) p.interface = "other";
    return p;
}

} // namespace

struct NetworkWatch::State : std::enable_shared_from_this<NetworkWatch::State> {
    std::function<void()> changed;
    std::atomic<bool> alive{true};
    std::atomic<bool> pending{false};
    nw_path_monitor_t monitor = nil;
    dispatch_queue_t queue = nil;
    // Monitor queue only.
    bool first = true;
    PathInfo last;

    void fire() {
        if (!alive || pending.exchange(true)) return;
        Dispatcher::post([self = shared_from_this()] {
            self->pending = false;
            if (self->alive && self->changed) self->changed();
        });
    }

    void onPath(const PathInfo& p, bool simulated) {
        gMetered = p.metered();
        {
            std::lock_guard lock(gMutex);
            gDescription = p.describe();
        }
        if (first) {
            first = false;
            last = p;
            ST_LOG_INFO("app", "network path at start: {}", p.describe());
            return;
        }
        if (p == last) return;   // the monitor repeats a path when something we don't look at changed
        const bool cameBack = p.available && !last.available;
        last = p;
        ST_LOG_INFO("app", "network path{}: {}{}", simulated ? " (simulated)" : "", p.describe(),
                    cameBack ? " (back)" : "");
        if (p.available) fire();
    }
};

bool NetworkWatch::metered() { return gMetered; }

std::string NetworkWatch::describePath() {
    std::lock_guard lock(gMutex);
    return gDescription;
}

void NetworkWatch::simulatePath(bool available, bool expensive, bool constrained) {
    std::shared_ptr<State> s;
    {
        std::lock_guard lock(gMutex);
        s = gCurrent.lock();
    }
    if (!s || !s->queue) return;
    PathInfo p;
    p.available = available;
    p.expensive = expensive;
    p.constrained = constrained;
    p.interface = !available ? "none" : expensive ? "cellular" : "wifi";
    dispatch_async(s->queue, ^{
        if (s->alive) s->onPath(p, true);
    });
}

NetworkWatch::NetworkWatch(std::function<void()> changed) : state_(std::make_shared<State>()) {
    state_->changed = std::move(changed);
    state_->queue = dispatch_queue_create("az.electra.network-watch", DISPATCH_QUEUE_SERIAL);
    state_->monitor = nw_path_monitor_create();
    if (!state_->monitor) {
        ST_LOG_WARN("app", "network watch unavailable: retries wait for their backoff");
        return;
    }
    {
        std::lock_guard lock(gMutex);
        gCurrent = state_;
    }
    // The handler holds the state weakly: it may still run once after the destructor (the monitor's cancel is asynchronous).
    std::weak_ptr<State> weak = state_;
    nw_path_monitor_set_update_handler(state_->monitor, ^(nw_path_t path) {
        const auto s = weak.lock();
        if (!s || !s->alive) return;
        s->onPath(readPath(path), false);
    });
    nw_path_monitor_set_queue(state_->monitor, state_->queue);
    nw_path_monitor_start(state_->monitor);
    handle_ = state_.get();
    ST_LOG_INFO("app", "network watch: nw_path_monitor");
}

NetworkWatch::~NetworkWatch() {
    state_->alive = false;
    if (state_->monitor) nw_path_monitor_cancel(state_->monitor);
}

} // namespace st::app
#endif
