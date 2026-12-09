#pragma once
// Tells the UI thread when the PC's network connectivity changes, so something waiting to try again after a network
// failure (the Spotify session's connect and token renewal) goes at once instead of when its backoff wait ends.
// Windows 10 2004+: NotifyNetworkConnectivityHintChange (fires only when internet access comes back); older ones:
// NotifyIpInterfaceChange (any interface change: an address, an adapter coming up). Both resolved at runtime; changes
// arriving close together make one call.
#include "core/Async.h"

#include <atomic>
#include <functional>
#include <memory>
#include <string>

namespace st::app {

class NetworkWatch {
public:
    // `changed` runs on the UI thread (Dispatcher).
    explicit NetworkWatch(std::function<void()> changed);
    ~NetworkWatch();
    NetworkWatch(const NetworkWatch&) = delete;
    NetworkWatch& operator=(const NetworkWatch&) = delete;

    bool active() const { return handle_ != nullptr; }

#if defined(ST_IOS) && ST_IOS
    // iPadOS (P10.2): whether the current path is metered: cellular / a Personal Hotspot (nw_path_is_expensive) or Low
    // Data Mode (nw_path_is_constrained). False before the first path. Any thread.
    static bool metered();
    // The last path in words ("satisfied wifi, not metered"), for the touch demo.
    static std::string describePath();
    // Touch demo: hands the watcher a made-up path as if the monitor had reported it (the simulator has no cellular).
    static void simulatePath(bool available, bool expensive, bool constrained);
#endif

    struct State;   // shared with the OS callback (outlives this object until the callback is cancelled)

private:
    std::shared_ptr<State> state_;
    void* handle_ = nullptr;
};

} // namespace st::app
