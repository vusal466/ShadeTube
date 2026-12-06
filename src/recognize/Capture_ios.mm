// Song recognition capture on iPadOS (see Capture.h), after Capture_mac.mm.
//
// Microphone only: the default input through miniaudio's Core Audio backend, asked for 16 kHz mono float (miniaudio
// converts), so the samples go straight to deliver() from the device's callback. A device that stops (a route change,
// a media-services reset) is reopened on the current route, retried for 4 s as on Linux and macOS. Access: the system
// asks once (the app's NSMicrophoneUsageDescription, AVAudioApplication.requestRecordPermission); start() waits for
// that answer on the session's thread, and a denied microphone is AccessDenied - Core Audio would deliver silence.
//
// System sound: iOS has no capture of what other apps (or this one) play, so Source::System reports NoDevice. The
// recognition page offers the microphone only on iOS (P10).
//
// Audio session: recording needs the PlayAndRecord category (default to speaker, A2DP kept) while the capture device
// is open; close() puts the Playback category back. TODO(P7/P10): route both through audio/AudioSession_ios.mm so the
// interruption and route observers know about the switch.
#include "recognize/Capture.h"

#include "audio/Platform.h"
#include "core/Log.h"
#include "recognize/Signature.h"

#include <miniaudio.h>

#import <AVFoundation/AVFoundation.h>

#include <chrono>
#include <memory>
#include <vector>

namespace st::recognize {

namespace {

constexpr char kTag[] = "recognize";

// The microphone permission: asked when it was never answered (the prompt; up to a minute for the answer). Without the
// usage description in Info.plist iOS ends the process on the first microphone access, so that is "not allowed".
bool microphoneAllowed() {
    if (![NSBundle.mainBundle objectForInfoDictionaryKey:@"NSMicrophoneUsageDescription"]) {
        ST_LOG_WARN(kTag, "no NSMicrophoneUsageDescription in Info.plist: the microphone can't be asked for");
        return false;
    }
    switch (AVAudioApplication.sharedInstance.recordPermission) {
    case AVAudioApplicationRecordPermissionGranted: return true;
    case AVAudioApplicationRecordPermissionDenied: return false;
    case AVAudioApplicationRecordPermissionUndetermined: break;
    }
    dispatch_semaphore_t answered = dispatch_semaphore_create(0);
    __block BOOL granted = NO;
    [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL ok) {
        granted = ok;
        dispatch_semaphore_signal(answered);
    }];
    dispatch_semaphore_wait(answered, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
    return granted;
}

} // namespace

struct Capture::Device {
    Capture* owner = nullptr;
    ma_context context{};
    ma_device device{};
    bool contextOpen = false;
    bool open = false;
    std::atomic<bool> stopped{false};   // Core Audio stopped it (the route went away)

    ~Device() { close(); }

    ma_result start() {
        close();
        stopped = false;
        ma_context_config contextConfig = ma_context_config_init();
        contextConfig.coreaudio.sessionCategory = ma_ios_session_category_play_and_record;
        contextConfig.coreaudio.sessionCategoryOptions =
            ma_ios_session_category_option_default_to_speaker | ma_ios_session_category_option_allow_bluetooth_a2dp;
        contextConfig.coreaudio.noAudioSessionDeactivate = MA_TRUE;   // the player's session stays active
        const ma_backend backends[] = {ma_backend_coreaudio};
        ma_result r = ma_context_init(backends, 1, &contextConfig, &context);
        if (r != MA_SUCCESS) return r;
        contextOpen = true;
        ma_device_config cfg = ma_device_config_init(ma_device_type_capture);
        cfg.capture.format = ma_format_f32;
        cfg.capture.channels = 1;
        cfg.sampleRate = kSampleRate;
        cfg.periodSizeInMilliseconds = 20;
        cfg.pUserData = this;
        cfg.dataCallback = [](ma_device* d, void*, const void* in, ma_uint32 frames) {
            auto* self = static_cast<Device*>(d->pUserData);
            if (in && frames) self->owner->deliver(static_cast<const float*>(in), frames, 1, kSampleRate, false);
        };
        cfg.notificationCallback = [](const ma_device_notification* n) {
            if (n->type == ma_device_notification_type_stopped)
                static_cast<Device*>(n->pDevice->pUserData)->stopped = true;
        };
        r = ma_device_init(&context, &cfg, &device);
        if (r != MA_SUCCESS) {
            close();
            return r;
        }
        open = true;
        r = ma_device_start(&device);
        if (r != MA_SUCCESS) close();
        return r;
    }
    void close() {
        if (open) ma_device_uninit(&device);   // waits for a callback in progress
        open = false;
        if (contextOpen) {
            ma_context_uninit(&context);
            contextOpen = false;
            // The player's category again (a failure only means the session was not ours to change).
            [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:nil];
        }
    }
};

bool Capture::outputHeldExclusively() { return false; }

bool Capture::start(Source source) {
    stop();
    source_ = source;
    error_ = CaptureError::None;
    level_ = 0;
    reopened_ = 0;
    {
        std::lock_guard lock(mutex_);
        out_.clear();
    }
    newConversion();
    if (source == Source::System) return startSystem();
    if (!microphoneAllowed()) {
        ST_LOG_WARN(kTag, "the microphone is not allowed (Settings › Privacy & Security › Microphone)");
        error_ = CaptureError::AccessDenied;
        return false;
    }
    auto d = std::make_shared<Device>();
    d->owner = this;
    if (const ma_result r = d->start(); r != MA_SUCCESS) {
        ST_LOG_WARN(kTag, "the microphone can't be captured ({})", ma_result_description(r));
        error_ = r == MA_NO_DEVICE || r == MA_DEVICE_TYPE_NOT_SUPPORTED ? CaptureError::NoDevice : CaptureError::Failed;
        return false;
    }
    ownIncluded_ = false;
    thread_ = std::jthread([this, d](std::stop_token st) {
        audio::plat::setThreadName("st-capture");
        run(st, d);
    });
    return true;
}

// No system-sound capture on iOS (no process tap, no loopback): the same answer as a PC without an output device.
bool Capture::startSystem() {
    ST_LOG_WARN(kTag, "capturing the system sound is not possible on iOS");
    error_ = CaptureError::NoDevice;
    return false;
}

void Capture::stop() {
    if (!thread_.joinable()) return;
    thread_.request_stop();   // the loop looks every 20 ms
    thread_.join();
    level_ = 0;
}

// The samples come in on Core Audio's thread (the device's callback); this thread only watches for the device stopping.
void Capture::run(std::stop_token st, std::shared_ptr<Device> d) {
    auto lastOk = std::chrono::steady_clock::now();
    while (!st.stop_requested()) {
        if (!d->stopped) {
            lastOk = std::chrono::steady_clock::now();
            audio::plat::sleepMs(20);
            continue;
        }
        d->close();          // no callback runs from here on
        newDeviceFormat();
        ma_result r = d->start();   // the current route's input
        if (r == MA_SUCCESS) {
            ++reopened_;
            ST_LOG_INFO(kTag, "capture reopened on the current microphone");
            continue;
        }
        if (std::chrono::steady_clock::now() - lastOk > std::chrono::seconds(4)) {
            ST_LOG_WARN(kTag, "no microphone to capture any more ({})", ma_result_description(r));
            error_ = CaptureError::NoDevice;
            break;
        }
        for (int i = 0; i < 25 && !st.stop_requested(); ++i) audio::plat::sleepMs(10);
    }
    d->close();
}

} // namespace st::recognize
