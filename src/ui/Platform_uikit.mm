// ui::sys on iPadOS (ui/Platform.h): the settings the widgets follow (accessibility switches, caret blink), the modifier /
// button state the window pieces report (uikit::sys, WindowUikit.h) and the US-layout key characters. Main thread only.
//
// Not in WindowUikit.h (a change W / the parent may want): `void st::ui::uikit::sys::notifySystemAppearanceChanged();`,
// defined here. Window_uikit.mm's traitCollectionDidChange: calls it when the interface style changed (it then runs the
// handler of ui::sys::setSystemAppearanceHandler). The UIAccessibility notifications (Reduce Motion, Darker System
// Colors, Reduce Transparency) are observed here and call it themselves.
#include "ui/Platform.h"

#if defined(ST_IOS) && ST_IOS
#import <UIKit/UIKit.h>

#include "core/Log.h"
#include "ui/WindowUikit.h"

#include <exception>
#include <functional>
#include <unordered_map>

namespace st::ui::uikit::sys {
void notifySystemAppearanceChanged();   // defined below
}

namespace st::ui {

namespace {

struct State {
    bool ctrl = false, shift = false, alt = false;
    unsigned buttons = 0;
    bool touch = true;
    std::unordered_map<uint32_t, wchar_t> layout;   // (vk << 1 | shift) -> character
    std::function<void()> appearanceHandler;
    bool observing = false;
};

State& state() {
    static State s;
    return s;
}

uint32_t layoutKey(UINT vk, bool shift) { return (static_cast<uint32_t>(vk) << 1) | (shift ? 1u : 0u); }

// The window scene the user is in: a foreground one if any, else the first.
UIWindowScene* activeScene() {
    UIWindowScene* first = nil;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene* ws = static_cast<UIWindowScene*>(scene);
        if (ws.activationState == UISceneActivationStateForegroundActive) return ws;
        if (!first) first = ws;
    }
    return first;
}

void observeAccessibility() {
    State& s = state();
    if (s.observing) return;
    s.observing = true;
    NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
    NSOperationQueue* main = NSOperationQueue.mainQueue;
    // The observer tokens are kept for the life of the process (the app never stops following the settings).
    static NSMutableArray* tokens = [NSMutableArray array];
    for (NSNotificationName name in @[UIAccessibilityReduceMotionStatusDidChangeNotification,
                                     UIAccessibilityDarkerSystemColorsStatusDidChangeNotification,
                                     UIAccessibilityReduceTransparencyStatusDidChangeNotification]) {
        id token = [nc addObserverForName:name
                                   object:nil
                                    queue:main
                               usingBlock:^(NSNotification* note) {
                                   (void)note;
                                   uikit::sys::notifySystemAppearanceChanged();
                               }];
        if (token) [tokens addObject:token];
    }
}

} // namespace

// ---- ui::sys -------------------------------------------------------------------------------------------------------------

namespace sys {

double caretBlinkMs() {
    if (UIAccessibilityIsReduceMotionEnabled()) return 0;   // a steady caret
    return 500.0;
}

double caretTimeoutMs() { return 10000.0; }

int wheelScrollLines() { return 3; }

bool clientAnimations() { return !UIAccessibilityIsReduceMotionEnabled(); }

bool highContrast() { return UIAccessibilityDarkerSystemColorsEnabled(); }

bool transparencyEffects() { return !UIAccessibilityIsReduceTransparencyEnabled(); }

bool keyDown(UINT vk) {
    const State& s = state();
    switch (vk) {
    case VK_CONTROL:
    case VK_LCONTROL:
    case VK_RCONTROL: return s.ctrl;
    case VK_SHIFT:
    case VK_LSHIFT:
    case VK_RSHIFT: return s.shift;
    case VK_MENU:
    case VK_LMENU:
    case VK_RMENU: return s.alt;
    case VK_LBUTTON: return (s.buttons & (1u << 1)) != 0;
    case VK_MBUTTON: return (s.buttons & (1u << 2)) != 0;
    case VK_RBUTTON: return (s.buttons & (1u << 3)) != 0;
    default: return false;   // VK_LWIN: the ⌘ key is Ctrl here (commandAsCtrl)
    }
}

wchar_t keyChar(UINT vk, bool shift) {
    const State& s = state();
    if (!s.layout.empty()) {
        auto it = s.layout.find(layoutKey(vk, shift));
        if (it != s.layout.end()) return it->second;
    }
    if (vk >= 'A' && vk <= 'Z') return static_cast<wchar_t>(shift ? vk : vk - 'A' + 'a');
    if (vk >= '0' && vk <= '9') {
        static const wchar_t shifted[] = L")!@#$%^&*(";   // US layout, the digit row
        return shift ? shifted[vk - '0'] : static_cast<wchar_t>(vk);
    }
    if (vk >= VK_NUMPAD0 && vk <= VK_NUMPAD9) return static_cast<wchar_t>(L'0' + (vk - VK_NUMPAD0));
    switch (vk) {
    case VK_SPACE: return L' ';
    case VK_OEM_1: return shift ? L':' : L';';
    case VK_OEM_PLUS: return shift ? L'+' : L'=';
    case VK_OEM_COMMA: return shift ? L'<' : L',';
    case VK_OEM_MINUS: return shift ? L'_' : L'-';
    case VK_OEM_PERIOD: return shift ? L'>' : L'.';
    case VK_OEM_2: return shift ? L'?' : L'/';
    case VK_OEM_3: return shift ? L'~' : L'`';
    case VK_OEM_4: return shift ? L'{' : L'[';
    case VK_OEM_5: return shift ? L'|' : L'\\';
    case VK_OEM_6: return shift ? L'}' : L']';
    case VK_OEM_7: return shift ? L'"' : L'\'';
    case VK_OEM_102: return shift ? L'|' : L'\\';
    case VK_MULTIPLY: return L'*';
    case VK_ADD: return L'+';
    case VK_SUBTRACT: return L'-';
    case VK_DECIMAL: return L'.';
    case VK_DIVIDE: return L'/';
    default: return 0;
    }
}

bool touchFirst() { return state().touch; }

bool systemDark() {
    UITraitCollection* traits = nil;
    // The scene's traits are the system's: an overrideUserInterfaceStyle the app sets on its own window or view controller
    // does not change them.
    if (UIWindowScene* scene = activeScene()) traits = scene.traitCollection;
    if (!traits) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        traits = UIScreen.mainScreen.traitCollection;
#pragma clang diagnostic pop
    }
    return traits && traits.userInterfaceStyle == UIUserInterfaceStyleDark;
}

void setSystemAppearanceHandler(std::function<void()> handler) {
    State& s = state();
    s.appearanceHandler = std::move(handler);
    if (s.appearanceHandler) observeAccessibility();
}

} // namespace sys

// ---- uikit::sys: written by W / T / K -------------------------------------------------------------------------------------

namespace uikit::sys {

void setModifiers(bool ctrl, bool shift, bool alt) {
    State& s = state();
    s.ctrl = ctrl;
    s.shift = shift;
    s.alt = alt;
}

void setButtons(unsigned mask) { state().buttons = mask; }

void noteInput(bool touch) { state().touch = touch; }

void setLayoutChar(UINT vk, bool shift, wchar_t ch) {
    State& s = state();
    if (ch == 0) s.layout.erase(layoutKey(vk, shift));
    else s.layout[layoutKey(vk, shift)] = ch;
}

void notifySystemAppearanceChanged() {
    try {
        const std::function<void()> handler = state().appearanceHandler;   // a copy: it may set another handler
        if (handler) handler();
    } catch (const std::exception& e) {
        ST_LOG_ERROR("ui", "system appearance handler failed: {}", e.what());
    } catch (...) {
        ST_LOG_ERROR("ui", "system appearance handler failed");
    }
}

} // namespace uikit::sys

} // namespace st::ui

#endif // ST_IOS
