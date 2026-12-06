#pragma once
// iPadOS: the UIKit lifecycle callbacks of the app delegate (main_ios.mm) -> App (docs/ipad/PLAN.md P6.4). Objective-C++
// callers only (AppLifecycle_ios.mm implements them). Main thread. `app` may be null (the app is not created yet / failed
// to start): the call then does nothing. None of them lets a C++ exception escape into UIKit.
#if defined(ST_IOS) && ST_IOS

namespace st::app {
class App;
}

namespace st::app::ioslife {

// applicationDidEnterBackground: the state quit would save is saved now (App::enteredBackground), inside a background task so
// the system does not suspend the process halfway. Nothing is stopped: the music plays on in the background.
void didEnterBackground(App* app);
// applicationWillEnterForeground: refresh (the network, Spotify's token, the system theme).
void willEnterForeground(App* app);
// applicationDidReceiveMemoryWarning: the release hooks of a hidden window (in the background everything that can be built
// again, on screen what is not painted).
void didReceiveMemoryWarning(App* app);
// applicationWillTerminate (the system may call it while the app runs; it does not for a suspended one): the same save.
void willTerminate(App* app);

} // namespace st::app::ioslife

#endif
