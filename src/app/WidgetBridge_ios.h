// iPadOS Home Screen widgets, the app's side (docs/DEVELOPMENT.md 3.96 "Widgets"): what Now Playing shows (Smtc_ios.mm)
// is written to widget/state.json in the App Group container with the covers as small JPEGs, the songs that played before
// it kept as "recents" (8), and the widgets reloaded (WidgetCenter, at most once a second). The widget extension is
// packaging/ios/widgets. Main thread only.
#pragma once
#if defined(ST_IOS) && ST_IOS
#include <cstdint>
#include <string>

namespace st::app::widgets {

struct NowPlaying {
    std::string title, artist;
    std::string videoId;    // a recent song's tap plays it (electra://widget/play?v=)
    std::string coverUrl;   // its cover, once setCover() saved it
    bool playing = false;
    int64_t positionMs = 0;   // now
    int64_t durationMs = 0;
};

void update(const NowPlaying& now);
// The cover's bytes (any image format UIImage reads), fetched by Smtc for `url`.
void setCover(const std::string& url, const std::string& bytes);
void clear();   // nothing plays: the widget shows the recents

// An electra://widget/... link (main_ios.mm): true when it was one. nowplaying opens Now Playing, play?v=<id> plays that
// song, open only brings the app forward.
bool openLink(const std::string& url);

} // namespace st::app::widgets
#endif
