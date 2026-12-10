#pragma once
// The app's AVAudioSession on iPadOS (docs/ipad/PLAN.md P7.1; docs/DEVELOPMENT.md 3.96).
//
// iOS decides who may play and where: the session's category says this app is a player (".playback": sound with the
// silent switch on and the screen locked, which also needs UIBackgroundModes "audio" in the Info.plist), activating
// it makes the app the one that plays, and the system tells about phone calls / Siri / other apps (interruptions) and
// about the output moving (headphones out, Bluetooth gone: route changes) with notifications. This file owns the
// session: MiniaudioOutput activates it before the first output opens; app/AudioFocus_ios turns the notifications
// into pause / resume.
//
// Threads: activate() may be called from any thread. The observers run on the thread the system posts on (the main
// thread for AVAudioSession); a handler must only hand its event on (the AudioFocus watcher posts to the UI thread).
#include <functional>
#include <string>
#include <vector>

namespace st::audio::session {

// One output of the current route (the speaker, wired headphones, a Bluetooth device, AirPlay, USB, HDMI ...).
struct Port {
    std::string uid;     // AVAudioSessionPortDescription.UID: stable for a device
    std::string type;    // AVAudioSessionPort...: "Speaker", "Headphones", "BluetoothA2DP" ...
    std::string name;    // what the user calls it
    bool personal = false;   // headphones, a headset, Bluetooth, AirPlay: sound only its owner hears
};

enum class RouteReason { Unknown, NewDeviceAvailable, OldDeviceUnavailable, CategoryChange, Override, WakeFromSleep,
                         NoSuitableRoute, ConfigurationChange };

// Category ".playback" (".playAndRecord" while recording), mode default, no mixing, then setActive(YES). Idempotent and cheap after the first success;
// registers the observers on the first call. Returns false (and logs why) when the system refused: the output then
// still tries to open (miniaudio leaves the session to this file).
bool activate();

// Recording (song recognition, recognize/Capture_ios.mm): on, the category is ".playAndRecord" (default to the speaker,
// Bluetooth A2DP kept, so the player's output stays where it is); off, ".playback" again. The session stays active, a
// media services reset puts back the current one, and the route observer sees the switch as a CategoryChange (the same
// output). Returns false (and logs why) when the system refused. Any thread.
bool setRecording(bool on);
bool recording();

// The outputs of the route now (empty before activate() or when none is connected).
std::vector<Port> outputs();
// "Speaker" / "Headphones, BluetoothA2DP:AirPods" ...: for logs.
std::string describeRoute();
// What the session runs at now: sample rate (Hz), I/O buffer (ms), output channels. Zeros before activate().
struct Format {
    double sampleRate = 0;
    double bufferMs = 0;
    int channels = 0;
};
Format format();

// An interruption began (a call, Siri, an alarm, another app took the audio) or ended; `shouldResume` is the
// system's hint on an end that playing may go on. One handler: the later call replaces the earlier; {} removes it.
void setInterruptionHandler(std::function<void(bool began, bool shouldResume)> handler);
// The route changed; `outputs()` is the new one. {} removes the handler.
void setRouteHandler(std::function<void(RouteReason reason)> handler);
// Media services were reset (rare: mediaserverd crashed). The session is already set up again when this runs; the
// engine's output notices its stream died and reopens.
void setMediaServicesResetHandler(std::function<void()> handler);

} // namespace st::audio::session
