// iPadOS: GLib's default main context driven from the main CFRunLoop (see GlibRunLoop_ios.h).
#include "core/GlibRunLoop_ios.h"

#include "core/Log.h"

#import <CoreFoundation/CoreFoundation.h>

#include <glib.h>

#include <fcntl.h>
#include <pthread.h>
#include <unistd.h>

#include <algorithm>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

namespace st::glibrunloop {

namespace {

constexpr char kTag[] = "runloop";

// Who owns the descriptor list: the main thread while Idle, the helper while Polling, the main thread again once Done.
enum class Phase { Idle, Polling, Done };

struct State {
    GMainContext* context = nullptr;
    CFRunLoopRef loop = nullptr;
    CFRunLoopObserverRef observer = nullptr;
    CFRunLoopSourceRef source = nullptr;
    int cancel[2] = {-1, -1};   // a byte here ends a poll early (uninstall)

    // Main thread only (never touched while Polling):
    std::vector<GPollFD> fds;   // what the last query returned; revents are filled in before check()
    gint maxPriority = G_MAXINT;
    gint count = 0;             // valid entries of fds

    // Handed over under `mutex`:
    std::mutex mutex;
    std::condition_variable wake;
    Phase phase = Phase::Idle;
    bool quit = false;
    std::vector<GPollFD> polled;   // fds + the cancel descriptor, owned by the helper while Polling
    gint timeout = -1;             // milliseconds, -1 = forever
    std::thread helper;
};

State* g_state = nullptr;

// The run loop must run once more (and so reach BeforeWaiting again) after work was done inside it.
void kick(State& s) {
    CFRunLoopSourceSignal(s.source);
    CFRunLoopWakeUp(s.loop);
}

void checkAndDispatch(State& s) {
    if (g_main_context_check(s.context, s.maxPriority, s.fds.data(), s.count)) g_main_context_dispatch(s.context);
}

// BeforeWaiting, main thread: ask GLib what it waits for, then either work or hand the wait to the helper.
void startCycle(State& s) {
    {
        std::lock_guard lock(s.mutex);
        if (s.phase != Phase::Idle || s.quit) return;   // a poll is in flight (or its result is about to be handled)
    }
    gint priority = G_MAXINT;
    const gboolean ready = g_main_context_prepare(s.context, &priority);
    gint timeout = -1;
    gint n = g_main_context_query(s.context, priority, &timeout, s.fds.data(), static_cast<gint>(s.fds.size()));
    while (n > static_cast<gint>(s.fds.size())) {
        s.fds.resize(static_cast<size_t>(n));
        n = g_main_context_query(s.context, priority, &timeout, s.fds.data(), static_cast<gint>(s.fds.size()));
    }
    s.maxPriority = priority;
    s.count = n;

    if (ready || timeout == 0) {
        // Something is due now: take the descriptors' state without waiting, run it, and come back after UIKit's turn.
        for (gint i = 0; i < n; ++i) s.fds[static_cast<size_t>(i)].revents = 0;
        if (n > 0) g_poll(s.fds.data(), static_cast<guint>(n), 0);
        checkAndDispatch(s);
        kick(s);
        return;
    }

    {
        std::lock_guard lock(s.mutex);
        s.polled.assign(s.fds.begin(), s.fds.begin() + n);
        GPollFD cancel{};
        cancel.fd = s.cancel[0];
        cancel.events = G_IO_IN;
        s.polled.push_back(cancel);
        s.timeout = timeout;
        s.phase = Phase::Polling;
    }
    s.wake.notify_one();
}

// BeforeWaiting. While the helper polls, the main thread may have run UIKit work that added GLib sources
// (Dispatcher::post from a UIKit callback, a postDelayed sooner than the poll's timeout). GLib does not wake the context
// for those: the main thread owns it, and GLib assumes its owner is not inside poll(). So the poll is ended here and the
// next cycle prepares again with them (one extra pass per run loop wake; none while the loop sleeps).
void observed(CFRunLoopObserverRef, CFRunLoopActivity, void* info) {
    State& s = *static_cast<State*>(info);
    bool polling;
    {
        std::lock_guard lock(s.mutex);
        polling = s.phase == Phase::Polling;
    }
    if (polling) {
        g_main_context_wakeup(s.context);
        return;
    }
    startCycle(s);
}

// The run loop source, main thread: the helper's poll ended (or a kick: nothing to do).
void performed(void* info) {
    State& s = *static_cast<State*>(info);
    {
        std::lock_guard lock(s.mutex);
        if (s.phase != Phase::Done) return;
        s.phase = Phase::Idle;
        for (gint i = 0; i < s.count; ++i) s.fds[static_cast<size_t>(i)].revents = s.polled[static_cast<size_t>(i)].revents;
    }
    checkAndDispatch(s);
    // The loop reaches BeforeWaiting again after this source: the next cycle starts there.
}

void helperMain(State* s) {
    (pthread_setname_np)("glib-poll");   // parenthesised: MacCompat.h's two-argument macro must not see it
    std::unique_lock lock(s->mutex);
    for (;;) {
        s->wake.wait(lock, [&] { return s->quit || s->phase == Phase::Polling; });
        if (s->quit) return;
        lock.unlock();
        g_poll(s->polled.data(), static_cast<guint>(s->polled.size()), s->timeout);   // `polled` is ours while Polling
        lock.lock();
        if (s->quit) return;
        s->phase = Phase::Done;
        lock.unlock();
        kick(*s);
        lock.lock();
    }
}

} // namespace

void install() {
    if (g_state) return;
    if (!pthread_main_np()) {
        ST_LOG_ERROR(kTag, "install() must run on the main thread");
        return;
    }
    auto s = std::make_unique<State>();
    s->context = g_main_context_default();
    if (!g_main_context_acquire(s->context)) {
        ST_LOG_ERROR(kTag, "the default GLib main context is owned by another thread");
        return;
    }
    if (pipe(s->cancel) != 0) {
        ST_LOG_ERROR(kTag, "pipe() failed");
        g_main_context_release(s->context);
        return;
    }
    s->loop = CFRunLoopGetMain();
    s->fds.resize(16);

    CFRunLoopSourceContext sourceContext{};
    sourceContext.info = s.get();
    sourceContext.perform = &performed;
    s->source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &sourceContext);
    CFRunLoopObserverContext observerContext{};
    observerContext.info = s.get();
    // Order 0: before Core Animation's commit (2000000), so what GLib's callbacks change is drawn in the same pass.
    s->observer = CFRunLoopObserverCreate(kCFAllocatorDefault, kCFRunLoopBeforeWaiting, true, 0, &observed, &observerContext);
    CFRunLoopAddSource(s->loop, s->source, kCFRunLoopCommonModes);
    CFRunLoopAddObserver(s->loop, s->observer, kCFRunLoopCommonModes);

    State* raw = s.get();
    g_state = s.release();
    raw->helper = std::thread(helperMain, raw);
    kick(*raw);   // the run loop may already be asleep: make it pass BeforeWaiting once
    ST_LOG_INFO(kTag, "GLib's main context runs in the main run loop");
}

void uninstall() {
    State* s = g_state;
    if (!s) return;
    if (!pthread_main_np()) {
        ST_LOG_ERROR(kTag, "uninstall() must run on the main thread");
        return;
    }
    g_state = nullptr;
    {
        std::lock_guard lock(s->mutex);
        s->quit = true;
    }
    s->wake.notify_all();
    const char byte = 1;
    (void)!write(s->cancel[1], &byte, 1);   // ends a poll in flight
    if (s->helper.joinable()) s->helper.join();
    CFRunLoopRemoveObserver(s->loop, s->observer, kCFRunLoopCommonModes);
    CFRunLoopSourceInvalidate(s->source);
    CFRelease(s->observer);
    CFRelease(s->source);
    close(s->cancel[0]);
    close(s->cancel[1]);
    g_main_context_release(s->context);
    delete s;
}

bool installed() { return g_state != nullptr; }

} // namespace st::glibrunloop
