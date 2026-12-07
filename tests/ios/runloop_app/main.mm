// P3.3: GLib's main context inside UIKit's run loop (core/GlibRunLoop_ios; docs/ipad/PLAN.md). A UIApplication app that
// posts 10 000 closures from 8 threads and a handful of timers through core/Dispatcher and checks that all of them run
// on the main thread, in the order each thread posted them, and that timers fire in delay order, never early, never
// once cancelled. Prints `runloop: ok (...)` or `runloop: FAILED: <why>` and exits (0, 1; 2 = the watchdog).
#import <UIKit/UIKit.h>

#include "core/Dispatcher.h"
#include "core/GlibRunLoop_ios.h"

#include <pthread.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

namespace {

using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
using st::Dispatcher;

constexpr int kThreads = 8;
constexpr int kPerThread = 1250;   // 8 x 1250 = 10 000

// Everything below is touched on the main thread only (the closures run there), except the atomics.
struct Result {
    std::string failure;
    int next[kThreads] = {};   // the index each thread's next closure must carry
    int doneThreads = 0;
    std::vector<int> timerOrder;
    bool cancelledRan = false;
    bool mainPosted = false;
    bool nestedPosted = false;
    bool finalTimer = false;
    bool uikitPost = false;   // a closure posted from a UIKit callback ran soon (GlibRunLoop_ios wakes its own poll)
    bool finished = false;
} g;
std::atomic<bool> g_wrongThread{false};   // set by the posting threads: isUiThread() was true off the main thread

constexpr int kExpectedTimers[] = {2, 4, 5, 3, 1, 7};   // by delay: 50, 100, 120, 200, 300, 450 ms

void fail(const std::string& why) {
    if (g.failure.empty()) g.failure = why;
}

void finish() {
    if (g.finished) return;
    g.finished = true;
    int ran = 0;
    for (int n : g.next) ran += n;
    if (ran != kThreads * kPerThread) fail("only " + std::to_string(ran) + " of 10000 closures ran");
    if (!g.mainPosted || !g.nestedPosted) fail("a closure posted from the main thread did not run");
    if (!g.uikitPost) fail("a closure posted from a UIKit callback did not run within 100 ms");
    if (g_wrongThread) fail("isUiThread() was true on another thread");
    if (g.cancelledRan) fail("a cancelled timer fired");
    if (g.timerOrder != std::vector<int>(std::begin(kExpectedTimers), std::end(kExpectedTimers))) {
        std::string got;
        for (int id : g.timerOrder) got += std::to_string(id) + " ";
        fail("timers fired in the order: " + got);
    }
    const int timers = static_cast<int>(g.timerOrder.size());
    if (g.failure.empty())
        std::printf("runloop: ok (%d closures from %d threads, %d timers)\n", ran, kThreads, timers);
    else
        std::printf("runloop: FAILED: %s\n", g.failure.c_str());
    std::fflush(stdout);
    usleep(1500000);   // simctl's console relay is asynchronous: an app that ends at once loses its last lines
    std::exit(g.failure.empty() ? 0 : 1);
}

void maybeFinish() {
    if (g.doneThreads == kThreads && g.finalTimer && g.uikitPost) finish();
}

void onClosure(int thread, int index) {
    if (!Dispatcher::isUiThread() || !pthread_main_np()) fail("a closure ran off the main thread");
    if (index != g.next[thread])
        fail("thread " + std::to_string(thread) + " ran closure " + std::to_string(index) + ", expected " +
             std::to_string(g.next[thread]));
    g.next[thread] = index + 1;
}

void onThreadDone(int thread) {
    if (g.next[thread] != kPerThread) fail("thread " + std::to_string(thread) + " is not done when its last closure runs");
    ++g.doneThreads;
    maybeFinish();
}

void postTimer(int id, std::chrono::milliseconds delay) {
    const auto posted = Clock::now();
    Dispatcher::postDelayed(delay, [id, delay, posted] {
        if (!Dispatcher::isUiThread()) fail("a timer ran off the main thread");
        // g_timeout_add rounds to whole milliseconds: 2 ms of slack, no more.
        if (Clock::now() - posted < delay - 2ms) fail("timer " + std::to_string(id) + " fired early");
        g.timerOrder.push_back(id);
        if (id == 7) g.finalTimer = true;
        maybeFinish();
    });
}

void poster(int thread) {
    if (Dispatcher::isUiThread()) g_wrongThread = true;
    for (int i = 0; i < kPerThread; ++i) Dispatcher::post([thread, i] { onClosure(thread, i); });
    Dispatcher::post([thread] { onThreadDone(thread); });
}

void startTest() {
    // The watchdog: CI must never hang.
    std::thread([] {
        std::this_thread::sleep_for(60s);
        std::printf("runloop: FAILED: watchdog (60 s): %d of %d threads done, %zu timers fired\n", g.doneThreads, kThreads,
                    g.timerOrder.size());
        std::fflush(stdout);
        _exit(2);
    }).detach();

    // From the main thread itself: a closure, and one it posts while running.
    Dispatcher::post([] {
        g.mainPosted = Dispatcher::isUiThread();
        Dispatcher::post([] { g.nestedPosted = true; });
    });

    // Timers are attached in the order of their delays (one from another thread, in between): GLib dispatches sources
    // that are due together in attach order, so a late first loop iteration cannot reorder them.
    postTimer(2, 50ms);
    postTimer(4, 100ms);
    std::thread([] {
        if (Dispatcher::isUiThread()) g_wrongThread = true;
        postTimer(5, 120ms);
    }).join();
    postTimer(3, 200ms);
    postTimer(1, 300ms);
    const uint64_t cancelled = Dispatcher::postDelayed(150ms, [] { g.cancelledRan = true; });
    if (cancelled == 0) fail("postDelayed returned no id");
    Dispatcher::cancelDelayed(cancelled);
    postTimer(7, 450ms);   // the last one: the cancelled 150 ms timer would have fired long before

    // From outside GLib: a UIKit (GCD main queue) callback, after every timer, while GLib's poll waits with no timeout.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 900 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        const auto posted = Clock::now();
        Dispatcher::post([posted] {
            const auto waited = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - posted).count();
            std::printf("runloop: a post from a UIKit callback ran after %lld ms\n", static_cast<long long>(waited));
            if (waited <= 100) g.uikitPost = true;
            else fail("a closure posted from a UIKit callback waited " + std::to_string(waited) + " ms");
            g.uikitPost = true;   // reported either way; fail() decides
            maybeFinish();
        });
    });

    for (int t = 0; t < kThreads; ++t) std::thread(poster, t).detach();
    std::printf("runloop: started\n");
    std::fflush(stdout);
}

} // namespace

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation AppDelegate
- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
    Dispatcher::init();
    st::glibrunloop::install();
    if (!st::glibrunloop::installed()) {
        std::printf("runloop: FAILED: install() did nothing\n");
        std::fflush(stdout);
        std::exit(1);
    }
    startTest();
    return YES;
}
@end

int main(int argc, char* argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
