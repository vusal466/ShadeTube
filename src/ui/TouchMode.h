#pragma once
// Touch mode (docs/ipad/PLAN.md P9.1): on iPadOS while the latest input was a finger or the Pencil (ui::sys::touchFirst).
// Widgets ask it where the desktop UI relies on hover: hover-only controls show without it (a song row's "more" button,
// the cards' play buttons), hidden hover targets stop taking taps, presses that act on button-down act on the tap's
// release instead (so a press that turns into a scroll does nothing), and hover tooltips are off. A mouse, a trackpad
// or a key press ends it until the next touch. Always false on Windows, Linux and macOS (constexpr: the desktop paths
// compile exactly as before).
#if defined(ST_IOS) && ST_IOS
#include "ui/Platform.h"

namespace st::ui {
inline bool touchMode() { return sys::touchFirst(); }
// A hover-revealed control's visibility (0..1): fully shown in touch mode.
inline float revealed(float hover) { return touchMode() ? 1.f : hover; }
} // namespace st::ui
#else
namespace st::ui {
constexpr bool touchMode() { return false; }
constexpr float revealed(float hover) { return hover; }
} // namespace st::ui
#endif
