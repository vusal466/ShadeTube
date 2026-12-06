// iPadOS keyboard (docs/ipad/PLAN.md P5.4; docs/ipad/P5-CONTRACT.md piece K): hardware keys (UIPress / UIKey) as the KeyEvents
// Window_gtk.cpp's keyPressed produces, the hidden UITextInput view that gives the on-screen keyboard, dictation and the input
// methods (Turkish / Azerbaijani layouts, CJK marked text) a place to type (their commits reach the focused widget as
// WM_CHAR-like characters: Access::typeChar), the keyboard frame (the bottom inset) and the ⌘-hold overlay's UIKeyCommands.
#if defined(ST_IOS) && ST_IOS

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#include "core/I18n.h"
#include "core/Log.h"
#include "core/Utf.h"
#include "ui/Platform.h"
#include "ui/WindowUikit.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>
#include <unordered_map>
#include <unordered_set>

namespace st::ui::uikit::kbd {
struct KbImpl;
}

// ==================================================================================================================
// The UITextInput document: positions and ranges are integer UTF-16 offsets into a scratch string.
// ==================================================================================================================

@interface STTextPosition : UITextPosition <NSCopying>
@property(nonatomic, assign) NSInteger offset;
+ (instancetype)positionWithOffset:(NSInteger)offset;
@end

@implementation STTextPosition
+ (instancetype)positionWithOffset:(NSInteger)offset {
    STTextPosition* p = [[STTextPosition alloc] init];
    p.offset = offset;
    return p;
}
- (id)copyWithZone:(NSZone*)zone {
    return self;   // immutable once handed out
}
@end

@interface STTextRange : UITextRange <NSCopying>
@property(nonatomic, strong) STTextPosition* from;
@property(nonatomic, strong) STTextPosition* to;
+ (instancetype)rangeFrom:(NSInteger)a to:(NSInteger)b;
- (NSRange)nsRange;
@end

@implementation STTextRange
+ (instancetype)rangeFrom:(NSInteger)a to:(NSInteger)b {
    if (a > b) std::swap(a, b);
    STTextRange* r = [[STTextRange alloc] init];
    r.from = [STTextPosition positionWithOffset:a];
    r.to = [STTextPosition positionWithOffset:b];
    return r;
}
- (UITextPosition*)start {
    return self.from;
}
- (UITextPosition*)end {
    return self.to;
}
- (BOOL)isEmpty {
    return self.from.offset == self.to.offset;
}
- (NSRange)nsRange {
    const NSInteger a = std::max<NSInteger>(0, self.from.offset), b = std::max<NSInteger>(a, self.to.offset);
    return NSMakeRange(static_cast<NSUInteger>(a), static_cast<NSUInteger>(b - a));
}
- (id)copyWithZone:(NSZone*)zone {
    return self;
}
@end

static NSInteger STOffsetOf(UITextPosition* p) {
    return [p isKindOfClass:[STTextPosition class]] ? ((STTextPosition*)p).offset : 0;
}

static NSRange STClampRange(NSRange r, NSUInteger len) {
    if (r.location == NSNotFound) return NSMakeRange(0, 0);
    if (r.location > len) r.location = len;
    if (r.location + r.length > len) r.length = len - r.location;
    return r;
}

// ==================================================================================================================
// STTextInputView: the invisible first responder while a text widget has the focus.
// ==================================================================================================================

@interface STTextInputView : UIView <UITextInput>
@property(nonatomic, assign) st::ui::uikit::kbd::KbImpl* impl;   // the controller's state; null after it is gone
@property(nullable, nonatomic, weak) id<UITextInputDelegate> inputDelegate;
// UITextInputTraits (the widget does its own correction: none of the system's)
@property(nonatomic) UITextAutocorrectionType autocorrectionType;
@property(nonatomic) UITextAutocapitalizationType autocapitalizationType;
@property(nonatomic) UITextSpellCheckingType spellCheckingType;
@property(nonatomic) UITextSmartQuotesType smartQuotesType;
@property(nonatomic) UITextSmartDashesType smartDashesType;
@property(nonatomic) UITextSmartInsertDeleteType smartInsertDeleteType;
@property(nonatomic) UITextInlinePredictionType inlinePredictionType;
@property(nonatomic) UIKeyboardType keyboardType;
@property(nonatomic) UIReturnKeyType returnKeyType;
@property(nonatomic) BOOL enablesReturnKeyAutomatically;
@property(nonatomic, getter=isSecureTextEntry) BOOL secureTextEntry;
- (void)resetDocument;
- (BOOL)hasMarked;
@end

namespace st::ui::uikit::kbd {

constexpr double kRepeatDelay = 0.45, kRepeatPeriod = 0.035;   // our own auto-repeat, only when UIKit sends none
constexpr double kDedupeWindow = 0.15;                         // a press and its UIKeyCommand are one key

// Modifier keys are tracked by their HID usage (0xE0..0xE7): bit n = usage 0xE0 + n.
constexpr unsigned kCtrlBits = 0x99,    // LeftControl, LeftGUI (⌘), RightControl, RightGUI
    kShiftBits = 0x22,                  // LeftShift, RightShift
    kAltBits = 0x44;                    // LeftAlt (⌥), RightAlt

// What a UIKey is to the shared widgets.
struct Mapped {
    UINT vk = 0;           // 0: not a key we know
    int mod = -1;          // 0..7 for a modifier key (HID 0xE0 + mod)
    bool typing = false;   // a key that types a character (letters, digits, punctuation, Space, keypad characters)
};

uint32_t firstScalar(NSString* s) {
    if (!s || s.length == 0) return 0;
    const unichar c = [s characterAtIndex:0];
    if (CFStringIsSurrogateHighCharacter(c) && s.length > 1) {
        const unichar d = [s characterAtIndex:1];
        if (CFStringIsSurrogateLowCharacter(d)) return CFStringGetLongCharacterForSurrogatePair(c, d);
    }
    return c;
}

// A scalar a key can type: not a control character, not UIKit's function-key private use area, not a lone surrogate.
bool isTextScalar(uint32_t c) {
    return c >= 32 && c != 127 && !(c >= 0x80 && c < 0xA0) && !(c >= 0xD800 && c <= 0xDFFF) && !(c >= 0xF700 && c <= 0xF8FF);
}

Mapped mapKey(UIKey* key) {
    Mapped m;
    const NSInteger hid = static_cast<NSInteger>(key.keyCode);   // UIKeyboardHIDUsage: the USB HID keyboard page
    if (hid >= 0xE0 && hid <= 0xE7) {
        m.mod = static_cast<int>(hid - 0xE0);
        switch (m.mod) {
        case 0: case 3: case 4: case 7: m.vk = VK_CONTROL; break;   // Control, and ⌘ (commandAsCtrl)
        case 1: case 5: m.vk = VK_SHIFT; break;
        default: m.vk = VK_MENU; break;                             // Option
        }
        return m;
    }
    if (hid >= 0x04 && hid <= 0x1D) {   // letters: the character the layout prints, else the key's US position
        m.typing = true;
        m.vk = static_cast<UINT>('A' + (hid - 0x04));
        NSString* c = key.charactersIgnoringModifiers;
        if (c.length == 1) {
            unichar ch = [c characterAtIndex:0];
            if (ch >= 'a' && ch <= 'z') ch = static_cast<unichar>(ch - 32);
            if (ch >= 'A' && ch <= 'Z') m.vk = ch;
        }
        return m;
    }
    if (hid >= 0x1E && hid <= 0x26) {   // 1..9 by position
        m.typing = true;
        m.vk = static_cast<UINT>('1' + (hid - 0x1E));
        return m;
    }
    if (hid == 0x27) {
        m.typing = true;
        m.vk = '0';
        return m;
    }
    if (hid >= 0x3A && hid <= 0x45) {
        m.vk = VK_F1 + static_cast<UINT>(hid - 0x3A);
        return m;
    }
    if (hid >= 0x68 && hid <= 0x73) {
        m.vk = VK_F13 + static_cast<UINT>(hid - 0x68);
        return m;
    }
    if (hid >= 0x59 && hid <= 0x61) {   // keypad 1..9
        m.typing = true;
        m.vk = VK_NUMPAD1 + static_cast<UINT>(hid - 0x59);
        return m;
    }
    struct Row {
        NSInteger hid;
        UINT vk;
        bool typing;
    };
    static const Row kRows[] = {
        {0x28, VK_RETURN, false}, {0x29, VK_ESCAPE, false}, {0x2A, VK_BACK, false}, {0x2B, VK_TAB, false},
        {0x2C, VK_SPACE, true},
        // punctuation by position (the US layout's key there), as vkFor's evdev table
        {0x2D, VK_OEM_MINUS, true}, {0x2E, VK_OEM_PLUS, true}, {0x2F, VK_OEM_4, true}, {0x30, VK_OEM_6, true},
        {0x31, VK_OEM_5, true}, {0x32, VK_OEM_5, true}, {0x33, VK_OEM_1, true}, {0x34, VK_OEM_7, true},
        {0x35, VK_OEM_3, true}, {0x36, VK_OEM_COMMA, true}, {0x37, VK_OEM_PERIOD, true}, {0x38, VK_OEM_2, true},
        {0x39, VK_CAPITAL, false}, {0x46, VK_SNAPSHOT, false}, {0x47, VK_SCROLL, false}, {0x48, VK_PAUSE, false},
        {0x49, VK_INSERT, false}, {0x4A, VK_HOME, false}, {0x4B, VK_PRIOR, false}, {0x4C, VK_DELETE, false},
        {0x4D, VK_END, false}, {0x4E, VK_NEXT, false}, {0x4F, VK_RIGHT, false}, {0x50, VK_LEFT, false},
        {0x51, VK_DOWN, false}, {0x52, VK_UP, false}, {0x53, VK_NUMLOCK, false}, {0x54, VK_DIVIDE, true},
        {0x55, VK_MULTIPLY, true}, {0x56, VK_SUBTRACT, true}, {0x57, VK_ADD, true}, {0x58, VK_RETURN, false},
        {0x62, VK_NUMPAD0, true}, {0x63, VK_DECIMAL, true}, {0x64, VK_OEM_102, true}, {0x65, VK_APPS, false},
        {0x75, VK_HELP, false}, {0x76, VK_APPS, false},
    };
    for (const Row& r : kRows) {
        if (r.hid == hid) {
            m.vk = r.vk;
            m.typing = r.typing;
            return m;
        }
    }
    return m;
}

bool repeatable(UINT vk) {
    return vk == VK_LEFT || vk == VK_RIGHT || vk == VK_UP || vk == VK_DOWN || vk == VK_BACK || vk == VK_DELETE ||
           vk == VK_PRIOR || vk == VK_NEXT;
}

// A key press and the UIKeyCommand for it can both arrive: whichever comes second inside kDedupeWindow is dropped.
struct Sig {
    UINT vk = 0;
    bool ctrl = false, shift = false, alt = false;
    double t = 0;
    bool matches(const KeyEvent& e, double now) const {
        return vk && vk == e.vk && ctrl == e.ctrl && shift == e.shift && alt == e.alt && now - t < kDedupeWindow;
    }
};
Sig g_lastPress, g_lastCommand;

Sig sigOf(const KeyEvent& e, double now) { return Sig{e.vk, e.ctrl, e.shift, e.alt, now}; }

// ------------------------------------------------------------------------------------------------------------------
// The state of one KeyboardController (the header declares no members: the instances live in a table by owner).
// ------------------------------------------------------------------------------------------------------------------
struct KbImpl {
    KeyboardController* owner = nullptr;
    Window* win = nullptr;
    __weak UIView* canvas = nil;
    STTextInputView* tv = nil;
    NSMutableArray* observers = nil;

    std::unordered_map<uint32_t, UINT> downKeys;   // HID usage -> the vk it pressed
    std::unordered_set<uint32_t> forwarded;        // presses handed on to UIKit (their release goes on too)
    unsigned modBits = 0;
    bool systemRepeats = false;                    // UIKit sends repeated pressesBegan itself: no timer then
    NSTimer* repeatTimer = nil;
    KeyEvent repeatEvent;
    uint32_t repeatHid = 0;
    double repeatStart = 0;

    bool needCanvas = true;                        // make the canvas first responder at the next chance
    bool userDismissed = false;                    // the user hid the keyboard: do not bring it back until the caret moves
    bool ourResign = false;
    Rect lastCaret, dismissedCaret, notifiedCaret;

    KbImpl(KeyboardController* o, Window& w, UIView* cv) : owner(o), win(&w), canvas(cv) {
        tv = [[STTextInputView alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
        tv.impl = this;
        [cv addSubview:tv];
        observers = [NSMutableArray array];
        NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
        KbImpl* me = this;
        id a = [nc addObserverForName:UIKeyboardWillChangeFrameNotification
                               object:nil
                                queue:[NSOperationQueue mainQueue]
                           usingBlock:^(NSNotification* n) { me->keyboardFrame(n, false); }];
        id b = [nc addObserverForName:UIKeyboardWillHideNotification
                               object:nil
                                queue:[NSOperationQueue mainQueue]
                           usingBlock:^(NSNotification* n) { me->keyboardFrame(n, true); }];
        [observers addObject:a];
        [observers addObject:b];
    }

    ~KbImpl() { shutdown(); }

    void shutdown() {
        stopRepeat();
        NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
        for (id o in observers) [nc removeObserver:o];
        [observers removeAllObjects];
        if (tv) {
            tv.impl = nullptr;
            if ([tv isFirstResponder]) [tv resignFirstResponder];
            [tv removeFromSuperview];
            tv = nil;
        }
    }

    bool textMode() const { return tv && [tv isFirstResponder]; }

    void reportHeldModifiers() const {
        sys::setModifiers((modBits & kCtrlBits) != 0, (modBits & kShiftBits) != 0, (modBits & kAltBits) != 0);
    }

    // ---- typing into the focused widget (WM_CHAR)

    void typeScalar(uint32_t ch) {
        try {
            Access::typeChar(*win, ch);
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "char handler failed: {}", ex.what());
        }
    }

    // Return / Tab from the on-screen keyboard are keys to the widgets (a TextBox submits on VK_RETURN), as GTK's keyPressed.
    void pressKey(UINT vk) {
        KeyEvent e;
        e.vk = vk;
        try {
            Access::keyDown(*win, e);
            Access::keyUp(*win, vk);
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
        }
    }

    void typeString(NSString* s) {
        const NSUInteger n = s.length;
        for (NSUInteger i = 0; i < n;) {
            const unichar c = [s characterAtIndex:i++];
            uint32_t cp = c;
            if (CFStringIsSurrogateHighCharacter(c) && i < n) {
                const unichar d = [s characterAtIndex:i];
                if (CFStringIsSurrogateLowCharacter(d)) {
                    cp = CFStringGetLongCharacterForSurrogatePair(c, d);
                    ++i;
                }
            }
            if (cp == '\r' || cp == '\n') {
                if (cp == '\r' && i < n && [s characterAtIndex:i] == '\n') ++i;
                pressKey(VK_RETURN);
            } else if (cp == '\t') {
                pressKey(VK_TAB);
            } else if (isTextScalar(cp)) {
                typeScalar(cp);
            }
        }
    }

    void backspace() { typeScalar(8); }

    // The caret in the text input view's coordinates (the view sits at the canvas' origin: canvas points).
    bool caretViewRect(CGRect* out) const {
        Rect r;
        bool ok = false;
        try {
            ok = Access::caretRect(*win, &r);
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "caretRect failed: {}", ex.what());
        }
        if (!ok) return false;
        const float z = win->zoom() > 0 ? win->zoom() : 1.f;
        *out = CGRectMake(r.x * z, r.y * z, std::max(1.f, r.w * z), std::max(1.f, r.h * z));
        return true;
    }

    // The user hid the on-screen keyboard (its dismiss key): the canvas takes the keys again until the caret moves.
    void textInputResigned() {
        if (ourResign) return;
        userDismissed = true;
        dismissedCaret = lastCaret;
        needCanvas = true;
    }

    // ---- hardware keys

    void stopRepeat() {
        if (repeatTimer) {
            [repeatTimer invalidate];
            repeatTimer = nil;
        }
        repeatHid = 0;
    }

    void armRepeat(const KeyEvent& e, uint32_t hid) {
        stopRepeat();
        repeatEvent = e;
        repeatEvent.repeat = true;
        repeatHid = hid;
        repeatStart = CACurrentMediaTime() + kRepeatDelay;
        KbImpl* me = this;
        NSTimer* t = [NSTimer timerWithTimeInterval:kRepeatPeriod repeats:YES block:^(NSTimer* timer) { me->repeatTick(); }];
        [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
        repeatTimer = t;
    }

    void repeatTick() {
        if (!repeatHid || !downKeys.count(repeatHid)) {
            stopRepeat();
            return;
        }
        if (CACurrentMediaTime() < repeatStart) return;
        try {
            sys::setModifiers(repeatEvent.ctrl, repeatEvent.shift, repeatEvent.alt);
            Access::keyDown(*win, repeatEvent);
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
        }
    }

    // One key goes down. True: taken here; false: UIKit's text input should see it too (printable keys while the text
    // input view is first responder, unclaimed ⌘ shortcuts).
    bool keyPressed(KeyEvent e, uint32_t hid, const Mapped& m, bool inTextMode) {
        const auto ins = downKeys.emplace(hid, e.vk);
        e.repeat = !ins.second;
        if (e.repeat && repeatHid == hid) {   // UIKit repeats the key itself: our timer is not needed
            systemRepeats = true;
            stopRepeat();
        }
        sys::noteInput(false);
        sys::setModifiers(e.ctrl, e.shift, e.alt);
        const double now = CACurrentMediaTime();
        if (!e.repeat && g_lastCommand.matches(e, now)) {   // the UIKeyCommand for this press already ran
            g_lastCommand.vk = 0;
            return true;
        }
        if (!e.repeat && m.typing && e.ch && !e.alt) sys::setLayoutChar(e.vk, e.shift, static_cast<wchar_t>(e.ch));
        bool handled = false;
        try {
            handled = Access::keyDown(*win, e);
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
            handled = true;
        }
        if (handled) {
            if (!e.repeat) {
                g_lastPress = sigOf(e, now);
                if (repeatable(e.vk) && !systemRepeats) armRepeat(e, hid);
            }
            return true;
        }
        if (m.typing && !e.ctrl) {
            if (inTextMode) {   // committed through UITextInput (insertText / marked text): dead keys, IME, layouts
                forwarded.insert(hid);
                return false;
            }
            if (e.ch >= 32 && e.ch != 127) typeScalar(e.ch);   // no text input: type it as GTK does without an input method
            return true;
        }
        if (e.ctrl) {   // an unclaimed ⌘ combination belongs to the system
            forwarded.insert(hid);
            return false;
        }
        return true;   // an unclaimed named key: UIKit must not move the scratch document's selection
    }

    // The key is up. True: taken here (UIKit never saw its press).
    bool keyReleased(uint32_t hid, UINT fallbackVk) {
        UINT vk = fallbackVk;
        if (const auto it = downKeys.find(hid); it != downKeys.end()) {
            vk = it->second;
            downKeys.erase(it);
        }
        if (repeatHid == hid) stopRepeat();
        if (vk) {
            try {
                Access::keyUp(*win, vk);
            } catch (const std::exception& ex) {
                ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
            }
        }
        return forwarded.erase(hid) == 0;
    }

    // A modifier key goes down / up (its vk is the logical modifier: Control and ⌘ are both VK_CONTROL).
    void modifierChanged(const Mapped& m, bool down) {
        const unsigned bit = 1u << m.mod;
        const unsigned mask = m.vk == VK_CONTROL ? kCtrlBits : m.vk == VK_SHIFT ? kShiftBits : kAltBits;
        const bool was = (modBits & mask) != 0;
        if (down) modBits |= bit;
        else modBits &= ~bit;
        const bool now = (modBits & mask) != 0;
        sys::noteInput(false);
        reportHeldModifiers();
        KeyEvent e;
        e.vk = m.vk;
        e.ctrl = (modBits & kCtrlBits) != 0;
        e.shift = (modBits & kShiftBits) != 0;
        e.alt = (modBits & kAltBits) != 0;
        try {
            if (down && !was) Access::keyDown(*win, e);
            else if (!down && was && !now) Access::keyUp(*win, m.vk);
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
        }
    }

    // One UIPress; down = began. True: taken here (the system must not see it).
    bool handlePress(UIPress* press, bool down) {
        UIKey* key = press.key;
        uint32_t hid = 0;
        Mapped m;
        KeyEvent e;
        if (key) {
            hid = static_cast<uint32_t>(key.keyCode);
            m = mapKey(key);
        } else if (press.type == UIPressTypePlayPause) {   // a media key that arrives as a plain press
            hid = 0x10000;
            m.vk = VK_MEDIA_PLAY_PAUSE;
        } else {
            return false;
        }
        if (!m.vk) return false;   // a key we have no code for
        if (m.mod >= 0) {
            modifierChanged(m, down);
            return false;   // the system keeps seeing modifiers
        }
        if (!down) {
            const bool taken = keyReleased(hid, m.vk);
            if (key) {
                const UIKeyModifierFlags f = key.modifierFlags;
                sys::setModifiers((f & (UIKeyModifierControl | UIKeyModifierCommand)) != 0, (f & UIKeyModifierShift) != 0,
                                  (f & UIKeyModifierAlternate) != 0);
            }
            return taken;
        }
        e.vk = m.vk;
        if (key) {
            const UIKeyModifierFlags f = key.modifierFlags;
            e.ctrl = (f & (UIKeyModifierControl | UIKeyModifierCommand)) != 0;   // ⌘ is the app's Ctrl
            e.shift = (f & UIKeyModifierShift) != 0;
            e.alt = (f & UIKeyModifierAlternate) != 0;
            if (m.typing) {
                uint32_t c = firstScalar(key.characters);
                if (!isTextScalar(c)) c = firstScalar(key.charactersIgnoringModifiers);
                e.ch = isTextScalar(c) ? c : 0;
            }
        }
        return keyPressed(e, hid, m, textMode());
    }

    bool presses(NSSet<UIPress*>* set, bool down) {
        bool all = true;
        try {
            for (UIPress* p in set)
                if (!handlePress(p, down)) all = false;
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
        }
        return all;
    }

    void cancelAll() {
        stopRepeat();
        for (const auto& [hid, vk] : downKeys) {
            try {
                Access::keyUp(*win, vk);
            } catch (const std::exception& ex) {
                ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
            }
        }
        downKeys.clear();
        forwarded.clear();
        modBits = 0;
        sys::setModifiers(false, false, false);
    }

    void inject(const KeyEvent& in) {
        KeyEvent e = in;
        e.repeat = false;
        sys::noteInput(false);
        sys::setModifiers(e.ctrl, e.shift, e.alt);
        try {
            const bool handled = Access::keyDown(*win, e);
            if (!handled && e.ch >= 32 && e.ch != 127 && !e.ctrl && !e.alt) Access::typeChar(*win, e.ch);
            Access::keyUp(*win, e.vk);
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "key handler failed: {}", ex.what());
        }
        reportHeldModifiers();
    }

    // ---- focus and the on-screen keyboard

    static bool sameSpot(const Rect& a, const Rect& b) { return std::fabs(a.x - b.x) < 0.5f && std::fabs(a.y - b.y) < 0.5f; }

    void sync() {
        try {
            UIView* cv = canvas;
            if (!cv || !tv || !cv.window) return;
            Rect r;
            const bool caret = Access::caretRect(*win, &r);
            const bool want = caret && Access::activeWindow() == win;
            if (want) {
                lastCaret = r;
                if (![tv isFirstResponder]) {
                    if (userDismissed && sameSpot(r, dismissedCaret)) {
                        // The keyboard stays hidden; hardware keys type through the canvas.
                        if (needCanvas && [cv canBecomeFirstResponder] && [cv becomeFirstResponder]) needCanvas = false;
                    } else {
                        userDismissed = false;
                        if ([tv becomeFirstResponder]) {
                            needCanvas = false;
                            notifiedCaret = r;
                        }
                    }
                } else if (![tv hasMarked] && (!sameSpot(r, notifiedCaret) || std::fabs(r.h - notifiedCaret.h) > 0.5f)) {
                    // The caret moved by itself (not by a composition): the system asks for its rectangle again.
                    notifiedCaret = r;
                    id<UITextInputDelegate> d = tv.inputDelegate;
                    [d selectionWillChange:tv];
                    [d selectionDidChange:tv];
                }
            } else {
                userDismissed = false;
                if ([tv isFirstResponder]) {
                    ourResign = true;
                    [tv resignFirstResponder];
                    ourResign = false;
                    [tv resetDocument];
                    needCanvas = true;
                }
                if (needCanvas) {
                    if ([cv canBecomeFirstResponder]) [cv becomeFirstResponder];
                    needCanvas = false;
                }
            }
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "keyboard sync failed: {}", ex.what());
        }
    }

    void deactivate() {
        cancelAll();
        if (tv) {
            if ([tv isFirstResponder]) {
                ourResign = true;
                [tv resignFirstResponder];
                ourResign = false;
            }
            [tv resetDocument];
        }
        userDismissed = false;
        needCanvas = true;
    }

    // ---- keyboard frame

    void keyboardFrame(NSNotification* n, bool hide) {
        try {
            UIView* cv = canvas;
            if (!cv || !win) return;
            NSDictionary* info = n.userInfo;
            NSNumber* local = info[UIKeyboardIsLocalUserInfoKey];
            if (local && !local.boolValue) return;   // another app's keyboard (Split View / Slide Over)
            float inset = 0;
            if (!hide && cv.window) {
                NSValue* v = info[UIKeyboardFrameEndUserInfoKey];
                if (v) {
                    const CGRect inWindow = [cv.window convertRect:v.CGRectValue fromWindow:nil];   // nil: screen coordinates
                    const CGRect inView = [cv convertRect:inWindow fromView:nil];
                    const CGRect bounds = cv.bounds;
                    const CGRect ov = CGRectIntersection(inView, bounds);
                    // A floating or undocked keyboard does not touch the bottom edge: it covers nothing.
                    if (!CGRectIsNull(ov) && !CGRectIsEmpty(ov) && CGRectGetMaxY(inView) >= CGRectGetMaxY(bounds) - 1.0) {
                        const float z = win->zoom() > 0 ? win->zoom() : 1.f;
                        inset = static_cast<float>(ov.size.height) / z;
                    }
                }
            }
            Access::setKeyboardInset(*win, inset);
        } catch (const std::exception& ex) {
            ST_LOG_ERROR("ui", "keyboard frame failed: {}", ex.what());
        }
    }
};

std::unordered_map<const KeyboardController*, std::unique_ptr<KbImpl>>& table() {
    static std::unordered_map<const KeyboardController*, std::unique_ptr<KbImpl>> t;
    return t;
}

KbImpl* implOf(const KeyboardController* c) {
    auto& t = table();
    const auto it = t.find(c);
    return it == t.end() ? nullptr : it->second.get();
}

// ------------------------------------------------------------------------------------------------------------------
// The ⌘-hold overlay: the app's default shortcuts (app/Shortcuts.cpp kActions; ⌘ is Ctrl here). A rebound key is not listed.
// ------------------------------------------------------------------------------------------------------------------
struct CmdSpec {
    const char* input;     // "<L>" "<R>" "<U>" "<D>" "<Home>": the arrow / Home key inputs, else the character
    NSInteger mods;
    UINT vk;
    const wchar_t* title;  // Turkish source text: tr() translates it
    bool priority;         // wantsPriorityOverSystemBehavior (letters and punctuation; arrows and Space keep key repeat)
};

constexpr NSInteger kCmd = UIKeyModifierCommand, kShift = UIKeyModifierShift, kAlt = UIKeyModifierAlternate;
constexpr NSInteger kModMask = UIKeyModifierCommand | UIKeyModifierShift | UIKeyModifierAlternate | UIKeyModifierControl;

const CmdSpec kCommands[] = {
    {" ", 0, VK_SPACE, L"Oynat / Duraklat", false},
    {"<R>", kCmd, VK_RIGHT, L"Sonraki şarkı", false},
    {"<L>", kCmd, VK_LEFT, L"Önceki şarkı", false},
    {"<U>", kCmd, VK_UP, L"Sesi aç", false},
    {"<D>", kCmd, VK_DOWN, L"Sesi kıs", false},
    {"<D>", kCmd | kAlt, VK_DOWN, L"Sesi kapat / aç", false},
    {"l", kCmd, 'L', L"Çalan şarkıyı beğen", true},
    {"s", kCmd, 'S', L"Karışık çalmayı aç / kapat", true},
    {"r", kCmd, 'R', L"Tekrar modunu değiştir", true},
    {"k", kCmd, 'K', L"Komut paleti", true},
    {"f", kCmd, 'F', L"Ara", true},
    {"<L>", kAlt, VK_LEFT, L"Geri git", false},
    {"<R>", kAlt, VK_RIGHT, L"İleri git", false},
    {"<Home>", kAlt, VK_HOME, L"Ana Sayfa", false},
    {",", kCmd, VK_OEM_COMMA, L"Ayarlar", true},
    {"b", kCmd, 'B', L"Kenar çubuğunu daralt / genişlet", true},
    {"a", kCmd | kShift, 'A', L"Arkadaş etkinliği paneli", true},
    {"l", kCmd | kShift, 'L', L"Tam ekran şarkı sözleri", true},
    {"v", kCmd | kShift, 'V', L"Video modunu aç / kapat", true},
    {"=", kCmd, VK_OEM_PLUS, L"Arayüzü büyüt", true},
    {"-", kCmd, VK_OEM_MINUS, L"Arayüzü küçült", true},
    {"0", kCmd, '0', L"Arayüz ölçeğini sıfırla", true},
};

NSString* inputFor(const char* in) {
    if (!std::strcmp(in, "<L>")) return UIKeyInputLeftArrow;
    if (!std::strcmp(in, "<R>")) return UIKeyInputRightArrow;
    if (!std::strcmp(in, "<U>")) return UIKeyInputUpArrow;
    if (!std::strcmp(in, "<D>")) return UIKeyInputDownArrow;
    if (!std::strcmp(in, "<Home>")) return UIKeyInputHome;
    return [NSString stringWithUTF8String:in];
}

NSString* nsString(const wchar_t* w) {
    const std::string u = st::toUtf8(w ? w : L"");
    NSString* s = [NSString stringWithUTF8String:u.c_str()];
    return s ? s : @"";
}

const CmdSpec* findSpec(UIKeyCommand* c) {
    NSString* in = c.input;
    const NSInteger mods = static_cast<NSInteger>(c.modifierFlags) & kModMask;
    if (!in) return nullptr;
    for (const CmdSpec& s : kCommands)
        if (s.mods == mods && [in isEqualToString:inputFor(s.input)]) return &s;
    return nullptr;
}

} // namespace st::ui::uikit::kbd

// ==================================================================================================================
// STTextInputView
// ==================================================================================================================

using st::ui::uikit::kbd::KbImpl;

@implementation STTextInputView {
    NSMutableString* _text;
    NSRange _sel;
    NSRange _marked;   // {NSNotFound, 0}: none
    NSDictionary* _markedTextStyle;
}
@synthesize inputDelegate = _inputDelegate;

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _text = [NSMutableString string];
        _sel = NSMakeRange(0, 0);
        _marked = NSMakeRange(NSNotFound, 0);
        self.alpha = 0;
        self.backgroundColor = [UIColor clearColor];
        self.isAccessibilityElement = NO;
        self.autocorrectionType = UITextAutocorrectionTypeNo;
        self.autocapitalizationType = UITextAutocapitalizationTypeNone;
        self.spellCheckingType = UITextSpellCheckingTypeNo;
        self.smartQuotesType = UITextSmartQuotesTypeNo;
        self.smartDashesType = UITextSmartDashesTypeNo;
        self.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
        self.inlinePredictionType = UITextInlinePredictionTypeNo;
        self.keyboardType = UIKeyboardTypeDefault;
        self.returnKeyType = UIReturnKeyDefault;
        self.enablesReturnKeyAutomatically = NO;
        self.secureTextEntry = NO;
        // No shortcuts bar (undo / redo / paste) above the on-screen keyboard or at the bottom of the screen.
        UITextInputAssistantItem* item = self.inputAssistantItem;
        item.leadingBarButtonGroups = @[];
        item.trailingBarButtonGroups = @[];
    }
    return self;
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    return nil;   // touches belong to the canvas under it
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (BOOL)resignFirstResponder {
    const BOOL r = [super resignFirstResponder];
    if (r && _impl) _impl->textInputResigned();
    return r;
}

- (BOOL)canPerformAction:(SEL)action withSender:(id)sender {
    return NO;   // no edit menu on a view that has no text
}

- (void)resetDocument {
    [_text setString:@""];
    _sel = NSMakeRange(0, 0);
    _marked = NSMakeRange(NSNotFound, 0);
}

- (BOOL)hasMarked {
    return _marked.location != NSNotFound;
}

// ---- hardware keys

- (void)pressesBegan:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
    if (!(_impl && _impl->owner->pressesBegan(presses, event))) [super pressesBegan:presses withEvent:event];
}
- (void)pressesEnded:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
    if (!(_impl && _impl->owner->pressesEnded(presses, event))) [super pressesEnded:presses withEvent:event];
}
- (void)pressesCancelled:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
    if (!(_impl && _impl->owner->pressesCancelled(presses, event))) [super pressesCancelled:presses withEvent:event];
}

// ---- UIKeyInput

- (BOOL)hasText {
    return YES;   // Backspace always arrives
}

// Committed text. It replaces the marked text (the preview was never typed into the widget).
- (void)insertText:(NSString*)text {
    if (!_impl || text.length == 0) return;
    [self resetDocument];
    _impl->typeString(text);
}

- (void)deleteBackward {
    if (!_impl) return;
    if (_marked.location != NSNotFound) {   // inside a composition: shorten the preview, the widget has none of it
        const NSRange m = STClampRange(_marked, _text.length);
        if (m.length > 0) {
            NSRange last = [_text rangeOfComposedCharacterSequenceAtIndex:NSMaxRange(m) - 1];
            if (last.location < m.location) last = m;
            [_text deleteCharactersInRange:last];
            const NSUInteger rest = m.length - last.length;
            _marked = rest ? NSMakeRange(m.location, rest) : NSMakeRange(NSNotFound, 0);
            _sel = NSMakeRange(m.location + rest, 0);
            return;
        }
        _marked = NSMakeRange(NSNotFound, 0);
    }
    _impl->backspace();
}

// ---- UITextInput: the scratch document

- (NSString*)textInRange:(UITextRange*)range {
    if (![range isKindOfClass:[STTextRange class]]) return @"";
    return [_text substringWithRange:STClampRange([(STTextRange*)range nsRange], _text.length)];
}

- (void)replaceRange:(UITextRange*)range withText:(NSString*)text {
    if (!_impl) return;
    // Whatever the system replaces is, for the widget, newly typed text (its real text is not ours to edit).
    [self resetDocument];
    if (text.length) _impl->typeString(text);
}

- (UITextRange*)selectedTextRange {
    const NSRange r = STClampRange(_sel, _text.length);
    return [STTextRange rangeFrom:static_cast<NSInteger>(r.location) to:static_cast<NSInteger>(NSMaxRange(r))];
}

- (void)setSelectedTextRange:(UITextRange*)range {
    if ([range isKindOfClass:[STTextRange class]]) _sel = STClampRange([(STTextRange*)range nsRange], _text.length);
}

- (UITextRange*)markedTextRange {
    if (_marked.location == NSNotFound) return nil;
    const NSRange r = STClampRange(_marked, _text.length);
    return [STTextRange rangeFrom:static_cast<NSInteger>(r.location) to:static_cast<NSInteger>(NSMaxRange(r))];
}

- (NSDictionary<NSAttributedStringKey, id>*)markedTextStyle {
    return _markedTextStyle;
}

- (void)setMarkedTextStyle:(NSDictionary<NSAttributedStringKey, id>*)style {
    _markedTextStyle = [style copy];
}

- (void)setMarkedText:(NSString*)markedText selectedRange:(NSRange)selectedRange {
    if (!markedText) markedText = @"";
    const NSRange target = STClampRange(_marked.location != NSNotFound ? _marked : _sel, _text.length);
    [_text replaceCharactersInRange:target withString:markedText];
    if (markedText.length == 0) {
        _marked = NSMakeRange(NSNotFound, 0);
        _sel = NSMakeRange(target.location, 0);
        return;
    }
    _marked = NSMakeRange(target.location, markedText.length);
    const NSUInteger loc = std::min<NSUInteger>(selectedRange.location == NSNotFound ? markedText.length : selectedRange.location,
                                                markedText.length);
    const NSUInteger len = std::min<NSUInteger>(selectedRange.length, markedText.length - loc);
    _sel = NSMakeRange(target.location + loc, len);
}

// The composition ends as typed text.
- (void)unmarkText {
    if (_marked.location == NSNotFound) return;
    NSString* committed = [_text substringWithRange:STClampRange(_marked, _text.length)];
    [self resetDocument];
    if (_impl && committed.length) _impl->typeString(committed);
}

- (UITextPosition*)beginningOfDocument {
    return [STTextPosition positionWithOffset:0];
}

- (UITextPosition*)endOfDocument {
    return [STTextPosition positionWithOffset:static_cast<NSInteger>(_text.length)];
}

- (UITextRange*)textRangeFromPosition:(UITextPosition*)from toPosition:(UITextPosition*)to {
    return [STTextRange rangeFrom:STOffsetOf(from) to:STOffsetOf(to)];
}

- (UITextPosition*)positionFromPosition:(UITextPosition*)position offset:(NSInteger)offset {
    const NSInteger o = std::clamp<NSInteger>(STOffsetOf(position) + offset, 0, static_cast<NSInteger>(_text.length));
    return [STTextPosition positionWithOffset:o];
}

- (UITextPosition*)positionFromPosition:(UITextPosition*)position inDirection:(UITextLayoutDirection)direction offset:(NSInteger)offset {
    switch (direction) {
    case UITextLayoutDirectionRight: return [self positionFromPosition:position offset:offset];
    case UITextLayoutDirectionLeft: return [self positionFromPosition:position offset:-offset];
    default: return position;   // one line: Up / Down stay where they are
    }
}

- (NSComparisonResult)comparePosition:(UITextPosition*)position toPosition:(UITextPosition*)other {
    const NSInteger a = STOffsetOf(position), b = STOffsetOf(other);
    return a < b ? NSOrderedAscending : a > b ? NSOrderedDescending : NSOrderedSame;
}

- (NSInteger)offsetFromPosition:(UITextPosition*)from toPosition:(UITextPosition*)toPosition {
    return STOffsetOf(toPosition) - STOffsetOf(from);
}

- (id<UITextInputTokenizer>)tokenizer {
    return [[UITextInputStringTokenizer alloc] initWithTextInput:self];   // new each time: it may keep the input view
}

- (UITextPosition*)positionWithinRange:(UITextRange*)range farthestInDirection:(UITextLayoutDirection)direction {
    if (direction == UITextLayoutDirectionLeft || direction == UITextLayoutDirectionUp) return range.start;
    return range.end;
}

- (UITextRange*)characterRangeByExtendingPosition:(UITextPosition*)position inDirection:(UITextLayoutDirection)direction {
    const NSInteger p = STOffsetOf(position);
    if (direction == UITextLayoutDirectionLeft || direction == UITextLayoutDirectionUp) return [STTextRange rangeFrom:0 to:p];
    return [STTextRange rangeFrom:p to:static_cast<NSInteger>(_text.length)];
}

- (NSWritingDirection)baseWritingDirectionForPosition:(UITextPosition*)position inDirection:(UITextStorageDirection)direction {
    return NSWritingDirectionNatural;
}

- (void)setBaseWritingDirection:(NSWritingDirection)writingDirection forRange:(UITextRange*)range {
}

// ---- UITextInput: geometry (the focused widget's caret; this view's origin is the canvas' origin)

- (CGRect)firstRectForRange:(UITextRange*)range {
    CGRect r;
    if (_impl && _impl->caretViewRect(&r)) return r;
    return CGRectMake(0, 0, 1, 20);
}

- (CGRect)caretRectForPosition:(UITextPosition*)position {
    CGRect r;
    if (_impl && _impl->caretViewRect(&r)) return CGRectMake(r.origin.x, r.origin.y, 1, r.size.height);
    return CGRectMake(0, 0, 1, 20);
}

- (NSArray<UITextSelectionRect*>*)selectionRectsForRange:(UITextRange*)range {
    return @[];
}

- (UITextPosition*)closestPositionToPoint:(CGPoint)point {
    return [self endOfDocument];
}

- (UITextPosition*)closestPositionToPoint:(CGPoint)point withinRange:(UITextRange*)range {
    return range.end;
}

- (UITextRange*)characterRangeAtPoint:(CGPoint)point {
    const NSInteger e = static_cast<NSInteger>(_text.length);
    return [STTextRange rangeFrom:e to:e];
}

- (UIView*)textInputView {
    return self;
}

@end

// ==================================================================================================================
// uikit::KeyboardController, mainKeyCommands(), performKeyCommand()
// ==================================================================================================================

namespace st::ui::uikit {

KeyboardController::KeyboardController(Window& window, UIView* canvas) {
    try {
        kbd::table()[this] = std::make_unique<kbd::KbImpl>(this, window, canvas);
    } catch (const std::exception& ex) {
        ST_LOG_ERROR("ui", "keyboard controller failed: {}", ex.what());
    }
}

KeyboardController::~KeyboardController() {
    auto& t = kbd::table();
    const auto it = t.find(this);
    if (it == t.end()) return;
    it->second->shutdown();
    t.erase(it);
}

bool KeyboardController::pressesBegan(NSSet<UIPress*>* presses, UIEvent*) {
    kbd::KbImpl* k = kbd::implOf(this);
    return k && k->presses(presses, true);
}

bool KeyboardController::pressesEnded(NSSet<UIPress*>* presses, UIEvent*) {
    kbd::KbImpl* k = kbd::implOf(this);
    return k && k->presses(presses, false);
}

bool KeyboardController::pressesCancelled(NSSet<UIPress*>* presses, UIEvent*) {
    kbd::KbImpl* k = kbd::implOf(this);
    return k && k->presses(presses, false);
}

void KeyboardController::sync() {
    if (kbd::KbImpl* k = kbd::implOf(this)) k->sync();
}

void KeyboardController::deactivate() {
    if (kbd::KbImpl* k = kbd::implOf(this)) k->deactivate();
}

void KeyboardController::injectKey(const KeyEvent& e) {
    if (kbd::KbImpl* k = kbd::implOf(this)) k->inject(e);
}

NSArray<UIKeyCommand*>* mainKeyCommands() {
    NSMutableArray<UIKeyCommand*>* list = [NSMutableArray array];
    try {
        for (const kbd::CmdSpec& s : kbd::kCommands) {
            UIKeyCommand* c = [UIKeyCommand keyCommandWithInput:kbd::inputFor(s.input)
                                                  modifierFlags:static_cast<UIKeyModifierFlags>(s.mods)
                                                         action:@selector(stKeyCommand:)
                                           discoverabilityTitle:kbd::nsString(i18n::tr(s.title))];
            c.wantsPriorityOverSystemBehavior = s.priority ? YES : NO;
            c.allowsAutomaticMirroring = NO;   // ⌘← stays "previous" in a right-to-left language
            [list addObject:c];
        }
    } catch (const std::exception& ex) {
        ST_LOG_ERROR("ui", "key commands failed: {}", ex.what());
    }
    return list;
}

void performKeyCommand(UIKeyCommand* command) {
    try {
        const kbd::CmdSpec* s = kbd::findSpec(command);
        Window* w = Access::activeWindow();
        if (!s || !w) return;
        kbd::KbImpl* k = nullptr;
        if (KeyboardController* kc = Access::keyboard(*w)) k = kbd::implOf(kc);
        // A plain key (Space) in a text field types: it is not the shortcut then.
        if (!(s->mods & (UIKeyModifierCommand | UIKeyModifierControl | UIKeyModifierAlternate))) {
            Rect r;
            if ((k && k->textMode()) || Access::caretRect(*w, &r)) return;
        }
        KeyEvent e;
        e.vk = s->vk;
        e.ctrl = (s->mods & (UIKeyModifierCommand | UIKeyModifierControl)) != 0;
        e.shift = (s->mods & UIKeyModifierShift) != 0;
        e.alt = (s->mods & UIKeyModifierAlternate) != 0;
        const double now = CACurrentMediaTime();
        if (kbd::g_lastPress.matches(e, now)) {   // the key press itself was handled already
            kbd::g_lastPress.vk = 0;
            return;
        }
        kbd::g_lastCommand = kbd::sigOf(e, now);
        sys::noteInput(false);
        sys::setModifiers(e.ctrl, e.shift, e.alt);
        Access::keyDown(*w, e);
        Access::keyUp(*w, e.vk);
        if (k) k->reportHeldModifiers();
        else sys::setModifiers(false, false, false);
    } catch (const std::exception& ex) {
        ST_LOG_ERROR("ui", "key command failed: {}", ex.what());
    }
}

} // namespace st::ui::uikit

#endif
