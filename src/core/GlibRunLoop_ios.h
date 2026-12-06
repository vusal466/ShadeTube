#pragma once
// iPadOS: runs GLib's DEFAULT main context from the main thread's CFRunLoop (docs/ipad/PLAN.md P3.3). UIKit owns that
// thread's run loop, so g_main_loop_run() cannot be used; core/Dispatcher_linux.cpp (post, postDelayed) and everything
// else that attaches sources to the default context relies on this instead.
//
// How: before the run loop sleeps (kCFRunLoopBeforeWaiting) the main thread asks GLib what it waits for
// (g_main_context_prepare / query). A helper thread poll()s those file descriptors for at most GLib's timeout (the wakeup
// descriptor that g_main_context_wakeup writes to, from Dispatcher::post on other threads, is one of them). When
// something is ready it signals a CFRunLoopSource on the main run loop, which runs g_main_context_check / dispatch on
// the main thread. Everything GLib runs therefore runs on the main thread, between UIKit's own work.
//
// Programs without UIKit (test programs under `simctl spawn`) do not call this: Dispatcher::pump() iterates the context
// directly. Do not call pump() on the main thread of a program that has installed this.
namespace st::glibrunloop {

// Main thread only (logs an error and does nothing otherwise); calling it again does nothing.
void install();
// Main thread only: stops the helper thread and detaches from the run loop. Safe without install().
void uninstall();
bool installed();

} // namespace st::glibrunloop
