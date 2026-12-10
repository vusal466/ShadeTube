// The AVAudioSession of the app on iPadOS (see AudioSession_ios.h).
#if defined(ST_IOS) && ST_IOS
#include "audio/AudioSession_ios.h"

#include "core/Log.h"

#import <AVFoundation/AVFoundation.h>

#include <algorithm>
#include <atomic>
#include <mutex>

namespace st::audio::session {

namespace {

constexpr const char* kTag = "audio";

struct State {
    std::mutex mutex;
    bool observing = false;
    std::atomic<bool> active{false};
    std::atomic<bool> recording{false};   // setRecording(): PlayAndRecord instead of Playback
    std::function<void(bool, bool)> onInterruption;
    std::function<void(RouteReason)> onRoute;
    std::function<void()> onReset;
    id tokens[3] = {nil, nil, nil};
};

State& st() {
    static State s;
    return s;
}

std::string str(NSString* s) { return s ? std::string([s UTF8String]) : std::string(); }

bool isPersonal(AVAudioSessionPort type) {
    return [type isEqualToString:AVAudioSessionPortHeadphones] || [type isEqualToString:AVAudioSessionPortBluetoothA2DP] ||
           [type isEqualToString:AVAudioSessionPortBluetoothLE] || [type isEqualToString:AVAudioSessionPortBluetoothHFP] ||
           [type isEqualToString:AVAudioSessionPortAirPlay] || [type isEqualToString:AVAudioSessionPortHeadsetMic];
}

RouteReason reasonOf(NSNumber* n) {
    if (!n) return RouteReason::Unknown;
    switch (static_cast<AVAudioSessionRouteChangeReason>(n.unsignedIntegerValue)) {
    case AVAudioSessionRouteChangeReasonNewDeviceAvailable: return RouteReason::NewDeviceAvailable;
    case AVAudioSessionRouteChangeReasonOldDeviceUnavailable: return RouteReason::OldDeviceUnavailable;
    case AVAudioSessionRouteChangeReasonCategoryChange: return RouteReason::CategoryChange;
    case AVAudioSessionRouteChangeReasonOverride: return RouteReason::Override;
    case AVAudioSessionRouteChangeReasonWakeFromSleep: return RouteReason::WakeFromSleep;
    case AVAudioSessionRouteChangeReasonNoSuitableRouteForCategory: return RouteReason::NoSuitableRoute;
    case AVAudioSessionRouteChangeReasonRouteConfigurationChange: return RouteReason::ConfigurationChange;
    default: return RouteReason::Unknown;
    }
}

// Category and activation: the part that is also redone after a media services reset.
bool configure() {
    AVAudioSession* s = [AVAudioSession sharedInstance];
    NSError* err = nil;
    // Mode default, no mixing: this app does not mix with other apps' audio (a call or another player interrupts it,
    // and ends the interruption with a resume hint). While recording (setRecording), PlayAndRecord with the output kept
    // on the speaker / Bluetooth A2DP rather than the receiver / hands-free profile.
    const bool rec = st().recording.load();
    NSString* category = rec ? AVAudioSessionCategoryPlayAndRecord : AVAudioSessionCategoryPlayback;
    const AVAudioSessionCategoryOptions options =
        rec ? AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetoothA2DP : 0;
    if (![s setCategory:category mode:AVAudioSessionModeDefault options:options error:&err]) {
        ST_LOG_WARN(kTag, "audio session: category {} refused: {}", rec ? "playAndRecord" : "playback",
                    str(err.localizedDescription));
        return false;
    }
    err = nil;
    if (![s setActive:YES error:&err]) {
        ST_LOG_WARN(kTag, "audio session: not activated: {}", str(err.localizedDescription));
        return false;
    }
    st().active.store(true);
    return true;
}

void observe() {
    State& d = st();
    std::lock_guard lock(d.mutex);
    if (d.observing) return;
    d.observing = true;
    NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
    AVAudioSession* s = [AVAudioSession sharedInstance];
    // queue:nil = on the posting thread; the handlers only hand the event on.
    d.tokens[0] = [nc addObserverForName:AVAudioSessionInterruptionNotification
                                  object:s
                                   queue:nil
                              usingBlock:^(NSNotification* n) {
                                  const auto type = static_cast<AVAudioSessionInterruptionType>(
                                      [n.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue]);
                                  const bool began = type == AVAudioSessionInterruptionTypeBegan;
                                  const auto opts = static_cast<AVAudioSessionInterruptionOptions>(
                                      [n.userInfo[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue]);
                                  const bool resume = !began && (opts & AVAudioSessionInterruptionOptionShouldResume);
                                  ST_LOG_INFO(kTag, "audio session interruption {}{}", began ? "began" : "ended",
                                              resume ? " (should resume)" : "");
                                  std::function<void(bool, bool)> fn;
                                  {
                                      std::lock_guard l(st().mutex);
                                      fn = st().onInterruption;
                                  }
                                  if (fn) fn(began, resume);
                              }];
    d.tokens[1] = [nc addObserverForName:AVAudioSessionRouteChangeNotification
                                  object:s
                                   queue:nil
                              usingBlock:^(NSNotification* n) {
                                  const RouteReason reason = reasonOf(n.userInfo[AVAudioSessionRouteChangeReasonKey]);
                                  ST_LOG_INFO(kTag, "audio route changed ({}): {}", static_cast<int>(reason), describeRoute());
                                  std::function<void(RouteReason)> fn;
                                  {
                                      std::lock_guard l(st().mutex);
                                      fn = st().onRoute;
                                  }
                                  if (fn) fn(reason);
                              }];
    d.tokens[2] = [nc addObserverForName:AVAudioSessionMediaServicesWereResetNotification
                                  object:s
                                   queue:nil
                              usingBlock:^(NSNotification*) {
                                  ST_LOG_WARN(kTag, "audio media services were reset: setting the session up again");
                                  st().active.store(false);
                                  configure();
                                  std::function<void()> fn;
                                  {
                                      std::lock_guard l(st().mutex);
                                      fn = st().onReset;
                                  }
                                  if (fn) fn();
                              }];
}

} // namespace

bool activate() {
    State& d = st();
    observe();
    if (d.active.load()) return true;
    static std::mutex once;   // the audio context and the watchers may ask at the same time: one sets it up, once
    std::lock_guard lock(once);
    if (d.active.load()) return true;
    const bool ok = configure();
    if (ok) {
        const Format f = format();
        ST_LOG_INFO(kTag, "audio session: {}, {:.0f} Hz, I/O buffer {:.1f} ms, {} ch, output {}", d.recording.load() ? "playAndRecord" : "playback",
                    f.sampleRate, f.bufferMs, f.channels, describeRoute());
    }
    return ok;
}

// The input of the current route ("MicrophoneBuiltIn:iPad Microphone"), "none" without one: for logs.
static std::string describeInput() {
    AVAudioSessionRouteDescription* r = [AVAudioSession sharedInstance].currentRoute;
    std::string s;
    for (AVAudioSessionPortDescription* p in r.inputs) {
        if (!s.empty()) s += ", ";
        s += str(p.portType) + ":" + str(p.portName);
    }
    return s.empty() ? std::string("none") : s;
}

bool setRecording(bool on) {
    State& d = st();
    observe();
    static std::mutex switching;   // one switch at a time (the capture's thread, the session's thread)
    std::lock_guard lock(switching);
    if (d.recording.load() == on && d.active.load()) return true;
    d.recording.store(on);
    d.active.store(false);   // configure() again: the category, then active
    const bool ok = configure();
    ST_LOG_INFO(kTag, "audio session: recording {} ({}), input {}, output {}", on ? "on" : "off",
                !ok ? "refused" : on ? "playAndRecord" : "playback", on ? describeInput() : std::string("-"), describeRoute());
    if (!ok && on) {
        d.recording.store(false);   // back to the player's category
        configure();
    }
    return ok;
}

bool recording() { return st().recording.load(); }

std::vector<Port> outputs() {
    std::vector<Port> out;
    for (AVAudioSessionPortDescription* p in [AVAudioSession sharedInstance].currentRoute.outputs) {
        Port port;
        port.uid = str(p.UID);
        port.type = str(p.portType);
        port.name = str(p.portName);
        port.personal = isPersonal(p.portType);
        out.push_back(std::move(port));
    }
    return out;
}

std::string describeRoute() {
    std::string s;
    for (const Port& p : outputs()) {
        if (!s.empty()) s += ", ";
        s += p.type.empty() ? std::string("?") : p.type;
        if (!p.name.empty() && p.name != p.type) s += ":" + p.name;
    }
    return s.empty() ? std::string("none") : s;
}

Format format() {
    Format f;
    if (!st().active.load()) return f;
    AVAudioSession* s = [AVAudioSession sharedInstance];
    f.sampleRate = s.sampleRate;
    f.bufferMs = s.IOBufferDuration * 1000.0;
    f.channels = static_cast<int>(s.outputNumberOfChannels);
    return f;
}

void setInterruptionHandler(std::function<void(bool, bool)> handler) {
    std::lock_guard l(st().mutex);
    st().onInterruption = std::move(handler);
}

void setRouteHandler(std::function<void(RouteReason)> handler) {
    std::lock_guard l(st().mutex);
    st().onRoute = std::move(handler);
}

void setMediaServicesResetHandler(std::function<void()> handler) {
    std::lock_guard l(st().mutex);
    st().onReset = std::move(handler);
}

} // namespace st::audio::session
#endif
