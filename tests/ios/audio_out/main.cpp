// audio_out (docs/ipad/PLAN.md P7): the engine's output (MiniaudioOutput) on its own, inside the iPad simulator. Opens the
// output, feeds it a tone for 3 s, stops it (what a seek does), starts it again for 2 s, and checks that the device
// consumed frames at about real time both times. Run with SHADETUBE_AUDIO_BACKEND=null (SIMCTL_CHILD_...) for the null
// device, or without it for Core Audio. Prints "audio_out: ok" or "audio_out: FAILED ...".
#include "audio/MiniaudioOutput.h"

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <thread>

using namespace st::audio;
namespace ch = std::chrono;

namespace {

// Feeds the output for `ms`; returns the frames written.
uint64_t feed(MiniaudioOutput& out, int ms, double& phase) {
    uint64_t total = 0;
    const auto t0 = ch::steady_clock::now();
    auto nextLog = t0;
    while (ch::duration_cast<ch::milliseconds>(ch::steady_clock::now() - t0).count() < ms) {
        uint32_t pad = 0;
        if (FAILED(out.padding(pad))) {
            std::printf("audio_out: padding failed\n");
            break;
        }
        const uint32_t room = out.writable(pad);
        if (room > 0) {
            float* data = nullptr;
            if (SUCCEEDED(out.getBuffer(room, data)) && data) {
                for (uint32_t i = 0; i < room; ++i) {
                    const float v = 0.05f * static_cast<float>(std::sin(phase));
                    phase += 2.0 * 3.14159265358979 * 440.0 / out.sampleRate();
                    data[2 * i] = data[2 * i + 1] = v;
                }
                out.releaseBuffer(room);
                total += room;
            }
        }
        if (ch::steady_clock::now() >= nextLog) {
            std::printf("audio_out:   t=%lld ms written=%llu padding=%u running=%d\n",
                        static_cast<long long>(ch::duration_cast<ch::milliseconds>(ch::steady_clock::now() - t0).count()),
                        static_cast<unsigned long long>(total), pad, out.running() ? 1 : 0);
            nextLog += ch::milliseconds(500);
        }
        std::this_thread::sleep_for(ch::milliseconds(4));
    }
    return total;
}

} // namespace

int main() {
    void* wake = plat::createEvent(false);
    MiniaudioOutput out(wake);
    const uint32_t rate = out.mixRate();
    const HRESULT hr = out.open(rate, 2);
    std::printf("audio_out: backend \"%s\", mix rate %u, open hr=0x%08x, device \"%s\"\n", MiniaudioOutput::backendName().c_str(), rate,
                static_cast<unsigned>(hr), "");
    if (FAILED(hr)) {
        std::printf("audio_out: FAILED (open)\n");
        return 1;
    }
    double phase = 0;
    bool ok = true;
    for (int round = 1; round <= 2; ++round) {
        const int ms = round == 1 ? 3000 : 2000;
        const HRESULT s = out.start();
        std::printf("audio_out: round %d: start hr=0x%08x\n", round, static_cast<unsigned>(s));
        const uint64_t frames = feed(out, ms, phase);
        const double seconds = static_cast<double>(frames) / out.sampleRate();
        // The ring (40 ms) is full at the start: the device consumed (frames - what is left) = about real time.
        std::printf("audio_out: round %d: %.2f s of audio taken in %.1f s\n", round, seconds, ms / 1000.0);
        if (seconds < ms / 1000.0 * 0.8) ok = false;
        out.stop();
    }
    out.close();
    std::printf(ok ? "audio_out: ok\n" : "audio_out: FAILED (the device did not take audio at real time)\n");
    std::fflush(stdout);
    return ok ? 0 : 1;
}
