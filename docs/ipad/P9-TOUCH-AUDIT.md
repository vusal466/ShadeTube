# P9.1 hover audit: what touch does where the desktop UI uses hover

The audit for PLAN.md P9.1. It started from `grep -rn "hover" src/ui src/app | grep -v "//"`: 461 lines in 92 files (without the
`_gtk` / `_win` / `_mac` / `_linux` files). Each place is in one of the groups below.

How touch reaches the widgets (`ui/Touch_uikit.mm`, P5.3):
- A finger sends a pointer move to its point, then a button down. When it lifts, it sends a button up and a pointer leave.
  So the "hover" of a finger lasts only while the finger is down.
- A pan cancels the press without a button up, unless the pressed widget or one of its ancestors has `Widget::touchDrag`.
- A long press is a right click, unless the window's press-and-hold takes the gesture (song preview).

Touch mode is `ui::touchMode()` (`ui/TouchMode.h`):
- On iPadOS it is true while the latest input was a finger or the Pencil (`ui::sys::touchFirst()`).
- A mouse, a trackpad or a key press ends it.
- On the desktop it is a `constexpr false`, so the desktop code compiles to what it was.

## 1. Hover reveals a control: changed for touch mode

| Place | Desktop | Touch mode |
|---|---|---|
| Song rows (`TrackTable`, Components.cpp) | "+ queue", heart and "⋯" fade in on the hovered row; a click selects; a double click plays | "⋯" is always shown. The heart shows only on liked songs, as on the desktop, and a hidden heart or queue button takes no taps. A recommendation's "×" stays shown. A press acts when the finger lifts (`touchRow_`, the release replays the press as a click), so a press that turns into a scroll does nothing. A tap plays the row, a tap on the number toggles pause, and a long press opens the row menu (right click). |
| Card play buttons (`MediaCard`, LibraryView grid, Home `QuickTile`, ArtistPage, SearchPage top result, BlendPage, SmartListsPage) | the round play button rises in on hover | always shown (`ui::revealed`). A tap on the cover opens the page; a tap on the button plays. |
| Station heart (RadioPage rows and tiles) | outline on hover | always shown (`ui::revealed`) |
| Station tile pencil (StationsUi) | on hover | always shown |
| Queue panel "×" (Shell.cpp `QueuePanel`) | removes on press, shown on hover | the hidden "×" takes no taps; a long press opens the row menu with "Sıradan kaldır" |

## 2. Tooltips

- `Window::updateHover` starts no tooltip in touch mode.
- A keyboard focus tooltip (Tab) still shows, because a key press ends touch mode.
- Icon buttons have no visible label without their tooltip. The iPad's ⌘-hold overlay (P5.4) and the accessibility labels (P10) cover part of this.

## 3. Drags that must keep the finger (`touchDrag = true`)

Before P9.1 no app widget set the flag, so on the iPad a finger on these widgets scrolled the page instead of moving them. Now set on:
- `ui::Slider` (the seek bar, volume, every settings slider);
- `ui::Knob` (the player bar's volume);
- `EqualizerView` (AudioSettings);
- the colour picker's `SvArea` and `HueBar` (ThemeStudioUi);
- `SidebarEdge` (the sidebar width).

A vertical pan that starts on a slider inside a scrolling settings page now moves the slider. The page scrolls only when the
pan starts beside it. Not done here, left for P9.3: reordering the queue panel, playlist rows and `HomeCustomize` rows. Those
start with a long press, so their lists keep scrolling.

## 4. Hover look only: no change needed

These places only change how something looks: an overlay tint, a brighter colour, a card's rise and shadow, an underline, a
ring. The same control works by tap. On touch the look shows while the finger is down (a press look).

**app:**
- Accounts, ArtistEventsUi, AudiobooksPage (the number turns into a play glyph; the row plays on tap)
- BrowseWidgets, ConnectScreen, CreditsUi, FriendActivity, HeadphoneEqSettings
- LyricSearch and SongInfoUi (the play glyph over the cover; the whole row is the target)
- LyricsPicker, LyricsShare, LyricsSync, MatchPicker, NowPlaying (links, lyric lines, the source picker), OfficialVideo
- PageWidgets, PodcastChapterList, PodcastsPage (play, download and "⋯" always shown), PodcastsSpotify, PrivateSessionUi
- RecognizeUi, SettingsCards, SettingsWidgets, Shell (nav items, the "Daha fazla" group, the player bar)
- StatsPage, SystemSettings, TagEditor, TrackColumns, WorldMapView

**ui:**
- `ui::Button`, `PlayButton`, `Toggle`, `Slider` (it grows on hover), `Knob`
- `TextBox`, Popups (menu rows), `Layout` (the scrollbar also shows while scrolling, `ScrollView::showScrollbar`)
- `Acrylic`, `MicroPaint`

## 5. Hover shows something that touch gets another way

- **Home shelf arrows (`ShelfArrow`, HomeWidgets):** they show while the pointer is over a shelf. A finger pans the shelf
  sideways instead (P5.3). During a press the arrows flash for a moment.
- **Seek bar time preview (`Slider::hoverFraction`, NowPlaying, the player bar):** shown while the finger is down on the bar.
- **Editable cover (`HeaderCover`, CollapsingHeader; PlaylistDetails):** the "edit" scrim is on hover. A tap opens the
  dialog (it acts on release); the scrim shows only during the press.
- **Submenus (Popups):** they open after 200 ms of hover. A tap on the parent item opens one (`Menu::onMouseUp`).
  Not yet checked on the device: whether the pointer leave after the lift closes it.
- **Sidebar edge (`SidebarEdge`):** the hairline lights on hover. The drag works (touchDrag); the hairline lights during it.

## 6. Not on iPadOS (gated) or desktop only

- MiniPlayer and its `MiniLayout` (no mini player, P6.3).
- VideoWindow and VideoMode's hover-revealed controls (video mode is P11).
- `OverlayDemo` (dev).
- DragDrop and DroppedFiles (P9.3).
- `PageTransition`, App.cpp (the hover is used for timing only).

## Defaults on first run

- List density: `Settings::compactLists = false` ("Rahat") is already the default. Its rows are 56 DIP, which is 56 pt at
  zoom 100, above the 44 pt minimum.
- Interface scale: `uiZoom = 100` is the default.
- Nothing changes for iOS.

## Double tap

- A double tap is a double click (UITouch `tapCount`; injected taps within 350 ms).
- In touch mode a song row plays on the first tap, so its double click is not used there; a tap on the song
that is already playing does not restart it.
