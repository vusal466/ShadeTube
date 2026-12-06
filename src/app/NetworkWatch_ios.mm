// NetworkWatch on iPadOS (see NetworkWatch.h): Network.framework's nw_path_monitor. Its update handler runs on a serial
// queue of ours with the current path; the first call is the path at start (remembered, not reported). After that a path
// that is usable (nw_path_status_satisfied: Wi-Fi, cellular, wired...) is the moment a waiting retry should go, whether the
// network has just come back or switched interface; a path that is not usable only clears the "was available" flag.
// Changes close together make one call (State::fire), which hops to the UI thread through st::Dispatcher.
#if defined(ST_IOS) && ST_IOS
#include "app/NetworkWatch.h"

#include "core/Dispatcher.h"
#include "core/Log.h"

#import <Network/Network.h>

namespace st::app {

struct NetworkWatch::State : std::enable_shared_from_this<NetworkWatch::State> {
    std::function<void()> changed;
    std::atomic<bool> alive{true};
    std::atomic<bool> pending{false};
    nw_path_monitor_t monitor = nil;
    dispatch_queue_t queue = nil;
    // Monitor queue only.
    bool first = true;
    bool wasAvailable = true;

    void fire() {
        if (!alive || pending.exchange(true)) return;
        Dispatcher::post([self = shared_from_this()] {
            self->pending = false;
            if (self->alive && self->changed) self->changed();
        });
    }

    void onPath(bool available) {
        if (first) {
            first = false;
            wasAvailable = available;
            return;
        }
        if (available) fire();
        wasAvailable = available;
    }
};

NetworkWatch::NetworkWatch(std::function<void()> changed) : state_(std::make_shared<State>()) {
    state_->changed = std::move(changed);
    state_->queue = dispatch_queue_create("az.electra.network-watch", DISPATCH_QUEUE_SERIAL);
    state_->monitor = nw_path_monitor_create();
    if (!state_->monitor) {
        ST_LOG_WARN("app", "network watch unavailable: retries wait for their backoff");
        return;
    }
    // The handler holds the state weakly: it may still run once after the destructor (the monitor's cancel is asynchronous).
    std::weak_ptr<State> weak = state_;
    nw_path_monitor_set_update_handler(state_->monitor, ^(nw_path_t path) {
        const auto s = weak.lock();
        if (!s || !s->alive) return;
        s->onPath(nw_path_get_status(path) == nw_path_status_satisfied);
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
