// Smtc on iPadOS (see Smtc.h): STUB until P7.3.
//
// TODO(P7.3): MPNowPlayingInfoCenter (title, artists, album, artwork as an MPMediaItemArtwork from a UIImage, duration,
// elapsed time, rate) and MPRemoteCommandCenter (play, pause, toggle, next, previous, change playback position, shuffle,
// repeat), copied from Smtc_mac.mm (mind its note on blocks capturing C++ references: capture the shared `alive` flag by
// value). Every method is a no-op that logs at debug level; init() reports the controls as unavailable, so the object stays
// inert and App carries on without them.
#if defined(ST_IOS) && ST_IOS
#include "app/Smtc.h"

#include "core/Log.h"

namespace st::app {

namespace {
constexpr const char* kTag = "nowplaying";
}

struct Smtc::Impl {
    bool logged = false;
};

Smtc::Smtc() : impl_(std::make_unique<Impl>()) {}

Smtc::~Smtc() = default;

bool Smtc::init(void*) {
    ST_LOG_DEBUG(kTag, "Now Playing and the remote commands are not on iPadOS yet (P7.3)");
    return false;
}

bool Smtc::ready() const { return false; }

void Smtc::setTrack(const catalog::Track& t) { ST_LOG_DEBUG(kTag, "setTrack (stub): {}", t.name); }

void Smtc::setPlaying(bool playing) { ST_LOG_DEBUG(kTag, "setPlaying (stub): {}", playing); }

void Smtc::setTimeline(int64_t positionMs, int64_t durationMs) {
    (void)positionMs;
    (void)durationMs;   // about once per second while playing: not logged
}

void Smtc::setNavigation(bool canPrevious, bool canNext) {
    ST_LOG_DEBUG(kTag, "setNavigation (stub): previous {}, next {}", canPrevious, canNext);
}

void Smtc::clear() { ST_LOG_DEBUG(kTag, "clear (stub)"); }

void Smtc::setVolume(double) {}   // Now Playing shows the system volume
void Smtc::setShuffle(bool on) { ST_LOG_DEBUG(kTag, "setShuffle (stub): {}", on); }
void Smtc::setLoop(Loop loop) { ST_LOG_DEBUG(kTag, "setLoop (stub): {}", static_cast<int>(loop)); }

} // namespace st::app
#endif
