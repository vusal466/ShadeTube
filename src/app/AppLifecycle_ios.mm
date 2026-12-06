// iPadOS: what the app does when UIKit moves it between foreground and background (docs/ipad/PLAN.md P6.4; the callbacks
// come from the app delegate in main_ios.mm). The lifecycle is not a quit: nothing is torn down, only saved or released.
#if defined(ST_IOS) && ST_IOS
#include "app/AppLifecycle_ios.h"

#import <UIKit/UIKit.h>

#include "app/App.h"
#include "core/Log.h"

#include <exception>

namespace st::app::ioslife {

namespace {

UIBackgroundTaskIdentifier g_task = UIBackgroundTaskInvalid;   // main thread only

void endTask() {
    if (g_task == UIBackgroundTaskInvalid) return;
    const UIBackgroundTaskIdentifier t = g_task;
    g_task = UIBackgroundTaskInvalid;
    [UIApplication.sharedApplication endBackgroundTask:t];
}

// Runs `fn` inside a background task: the system lets the process finish the writes before it suspends it (for a few
// seconds at most; the expiration handler only gives the task back, the save is synchronous and is over by then or killed).
template <class Fn>
void inBackgroundTask(Fn&& fn) {
    endTask();   // a task still open from an earlier call
    g_task = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"Electra save"
                                                        expirationHandler:^{
                                                            ST_LOG_WARN("app", "background: the save ran out of time");
                                                            endTask();
                                                        }];
    try {
        fn();
    } catch (const std::exception& e) {
        ST_LOG_ERROR("app", "lifecycle: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("app", "lifecycle: unknown exception");
    }
    endTask();
}

} // namespace

void didEnterBackground(App* app) {
    if (!app) return;
    inBackgroundTask([app] { app->enteredBackground(); });
}

void willEnterForeground(App* app) {
    endTask();
    if (!app) return;
    try {
        app->willEnterForeground();
    } catch (const std::exception& e) {
        ST_LOG_ERROR("app", "foreground: {}", e.what());
    }
}

void didReceiveMemoryWarning(App* app) {
    if (!app) return;
    try {
        app->memoryWarning(UIApplication.sharedApplication.applicationState == UIApplicationStateBackground);
    } catch (const std::exception& e) {
        ST_LOG_ERROR("app", "memory warning: {}", e.what());
    }
}

void willTerminate(App* app) {
    if (!app) return;
    inBackgroundTask([app] { app->enteredBackground(); });
}

} // namespace st::app::ioslife

#endif   // ST_IOS
