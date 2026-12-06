// Headphones, Bluetooth and calls on iPadOS (see AudioFocus.h): AVAudioSession's notifications (audio/AudioSession_ios).
//
// A device is the output of the session's current route (the port's UID). personal: wired headphones, a headset, Bluetooth
// (A2DP / LE / HFP) or AirPlay. iOS has one route, which it moves itself, so the only event the watcher reports for it is
// "the default output changed" (DefaultChanged): Rules turns a move from a personal device to the speaker (headphones out,
// the Bluetooth device gone) into "pause" and anything else into nothing, as on the other platforms. The device a user
// picked in Ayarlar does not exist here (the settings page shows "System").
//
// Calls: an interruption (a phone call, FaceTime, Siri, an alarm, another app's audio) is the call. Its start is
// CallStarted, its end CallEnded only when the system says the interruption "should resume"; AudioFocusUi runs the call
// rule "pause" on iOS whatever Ayarlar says (ducking is not something iOS leaves to an app). A pause the user made during
// the interruption stays: the rule resumes only what it paused itself.
//
// The session notifications arrive on the main thread; the sink only posts to the UI thread, so nothing here blocks.
#if defined(ST_IOS) && ST_IOS
#include "app/AudioFocus.h"

#include "audio/AudioSession_ios.h"
#include "core/Log.h"
#include "core/Utf.h"

#include <memory>
#include <mutex>

namespace st::app::audiofocus {

namespace {

Device defaultDevice() {
    const auto out = audio::session::outputs();
    if (out.empty()) return {};
    // Several outputs at once (AirPlay + a speaker) are rare: the first is the one the system lists as the main one.
    return {toWide(out.front().uid), out.front().personal};
}

} // namespace

namespace {

// What the session's handlers share with the watcher. They hold it by shared_ptr: a notification that is just being
// handled when the watcher goes finds the sink empty instead of a dead object.
struct Core {
    std::mutex mutex;
    std::function<void(const Watcher::Event&)> sink;
    std::wstring lastDefault;

    void report(const Watcher::Event& e) {
        std::function<void(const Watcher::Event&)> fn;
        {
            std::lock_guard lock(mutex);
            fn = sink;
        }
        if (fn) fn(e);
    }
};

} // namespace

struct Watcher::Impl {
    std::shared_ptr<Core> core = std::make_shared<Core>();
    bool running = false;
};

Watcher::Watcher(std::function<void(const Event&)> sink, std::wstring /*preferred*/, bool /*optOut*/) : impl_(std::make_unique<Impl>()) {
    std::shared_ptr<Core> core = impl_->core;
    core->sink = std::move(sink);
    audio::session::activate();   // the session may not be up yet (the first output opens later): the observers need it
    const Device now = defaultDevice();
    core->lastDefault = now.id;
    impl_->running = true;
    ST_LOG_INFO("audiofocus", "iPadOS: watching the audio route ({}) and interruptions", audio::session::describeRoute());
    core->report({Event::Kind::Init, now, false});

    audio::session::setRouteHandler([core](audio::session::RouteReason reason) {
        using R = audio::session::RouteReason;
        if (reason == R::CategoryChange || reason == R::ConfigurationChange) return;   // the same output
        const Device now = defaultDevice();
        {
            std::lock_guard lock(core->mutex);
            if (now.id == core->lastDefault) return;
            core->lastDefault = now.id;
        }
        core->report({Event::Kind::DefaultChanged, now, true});
    });
    audio::session::setInterruptionHandler([core](bool began, bool shouldResume) {
        if (began) core->report({Event::Kind::CallStarted, {}, false});
        else if (shouldResume) core->report({Event::Kind::CallEnded, {}, false});
    });
}

Watcher::~Watcher() {
    audio::session::setRouteHandler({});
    audio::session::setInterruptionHandler({});
    std::lock_guard lock(impl_->core->mutex);
    impl_->core->sink = nullptr;
    impl_->running = false;
}

void Watcher::setPreferred(std::wstring) {}
void Watcher::setOptOut(bool) {}
bool Watcher::running() const { return impl_ && impl_->running; }

} // namespace st::app::audiofocus
#endif
