// Headphones, Bluetooth and calls on iPadOS (see AudioFocus.h): the OS watcher part is not here yet.
//
// TODO(P7.4): AVAudioSession's route-change notification (oldDeviceUnavailable: headphones out, Bluetooth gone -> the "personal
// device went away" StateChanged event; the current route's outputs: AVAudioSessionPortHeadphones / BluetoothA2DP / BluetoothLE
// / BluetoothHFP / AirPlay are "personal") and its interruption notification (a call / Siri / another app: CallStarted /
// CallEnded). audio/AudioSession_ios.mm (P7.1) handles the session's own pause and resume meanwhile.
//
// Until then the watcher only reports Init with the default device unknown (what the Linux watcher does without a sound
// server), so AudioFocus' rules start and nothing else ever happens.
#if defined(ST_IOS) && ST_IOS
#include "app/AudioFocus.h"

#include "core/Log.h"

namespace st::app::audiofocus {

struct Watcher::Impl {
    std::function<void(const Event&)> sink;
};

Watcher::Watcher(std::function<void(const Event&)> sink, std::wstring /*preferred*/, bool /*optOut*/) : impl_(std::make_unique<Impl>()) {
    impl_->sink = std::move(sink);
    ST_LOG_INFO("audiofocus", "iPadOS: route and call events are not watched yet (P7.4)");
    if (impl_->sink) impl_->sink({Event::Kind::Init, {}, false});
}

Watcher::~Watcher() = default;

void Watcher::setPreferred(std::wstring) {}
void Watcher::setOptOut(bool) {}
bool Watcher::running() const { return false; }

} // namespace st::app::audiofocus
#endif
