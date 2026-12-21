#pragma once
// iPadOS: the contract between the pieces of ui::Window on UIKit (docs/ipad/PLAN.md P5; docs/ipad/P5-CONTRACT.md).
// Objective-C++ only (include from .mm files). Each piece lives in its own file and owns its half:
//
//   Window_uikit.mm        (W) ui::Window itself, STCanvasView, the frame loop, Access, the host view, STRootViewController
//   Touch_uikit.mm         (T) uikit::TouchController: touches, pan scrolling + fling, long press, hover, trackpad wheel
//   Keyboard_uikit.mm      (K) uikit::KeyboardController: hardware keys, UIKeyCommands, UITextInput, keyboard frame
//   Platform_uikit.mm      (P) ui::sys, uikit::sys state; Clipboard_uikit.mm, FileDialog_uikit.mm, NativeMenu_uikit.mm
//   Drop_uikit.mm          (D) files dropped from other apps (UIDropInteraction)
//
// The pieces never reach into each other's classes: only what is declared here. Window.h's private state is reached only
// by Access (a wrapper over WindowGtkAccess, Window_uikit.mm). Everything runs on the main thread.
#if defined(ST_IOS) && ST_IOS
#import <UIKit/UIKit.h>

#include "ui/Window.h"

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace st::ui::uikit {

// DIPs: UIKit points divided by the window's zoom (Window::zoom()). Every Point below is in window DIPs; a controller
// converts a CGPoint of the canvas view with fromView().
inline Point fromView(CGPoint p, float zoom) { return {static_cast<float>(p.x / zoom), static_cast<float>(p.y / zoom)}; }

// Modifier flags as the shared widgets see them (Window_gtk.cpp's MK_*): Ctrl includes the ⌘ key (commandAsCtrl).
constexpr uintptr_t kKeyShift = 0x0004, kKeyControl = 0x0008;

class TouchController;
class KeyboardController;

// ---- W: what the other pieces call -------------------------------------------------------------------------------------
// (Window_uikit.mm defines all of this through WindowGtkAccess; each call ends with the invalidate() GTK's handlers do.)
struct Access {
    // WM_MOUSEMOVE: hover, or the move of the capturing widget. `keys` = kKeyShift | kKeyControl.
    static void pointerMove(Window& w, Point p, uintptr_t keys);
    // WM_xBUTTONDOWN / DBLCLK at p (clicks 1 or 2). True when a widget took the press (it now captures the pointer).
    // `alt`: the Alt/Option key is held. Starts the press-and-hold timer like GTK's buttonPress when onHold is set.
    static bool pointerDown(Window& w, Point p, MouseButton b, int clicks, uintptr_t keys, bool alt);
    // WM_xBUTTONUP at p: the capturing widget's onMouseUp, or the end of a press and hold (onHoldEnd).
    static void pointerUp(Window& w, Point p, MouseButton b, uintptr_t keys);
    // The pointer left the view (hover ends, onPointerInside(false)); and re-entered through pointerMove.
    static void pointerLeave(Window& w);
    // The press ends without a click: the capturing widget sees a release outside it (GTK's captureLost). A hold ends.
    static void cancelPress(Window& w);
    // A widget captures the pointer now / a press and hold took the gesture (Window::holdTaken()).
    static bool hasCapture(const Window& w);
    static bool holdTaken(const Window& w);
    // The widget that captured the press (touch decides whether a pan may scroll: Widget::touchDrag, see Widget.h).
    static Widget* captureWidget(const Window& w);
    // The open overlays (menus, dialogs), topmost last (the touch demo's "tree").
    static std::vector<Widget*> overlays(const Window& w);
    // The widgets under p, innermost first, offered the wheel (Window_gtk.cpp's wheel). `wy`: + = away from the user
    // (content moves toward its start). `directPixels` = true: wy / wx are DIPs of finger movement (touch pan or its
    // fling), applied 1:1 by ScrollPhysics (ui::touchScrollPixels(), ScrollPhysics.h); false: notches (trackpad).
    // Ctrl + wheel is offered to Window::onCtrlWheel first when `keys` has kKeyControl and wy != 0. Returns false for no
    // widget taking it.
    static bool wheel(Window& w, Point p, float wy, float wx, uintptr_t keys, bool directPixels);
    // A key press / release: dispatchKey, then, if no widget took it, the control characters (Back, Return, Esc, Ctrl+A..Z)
    // as WM_CHAR would; `repeat` for auto-repeat. Returns true when it was taken (the caller must not also type it).
    static bool keyDown(Window& w, const KeyEvent& e);
    static void keyUp(Window& w, UINT vk);
    // WM_CHAR: a typed character (committed text) for the focused widget of the focus scope. Printable and the control
    // characters Window_gtk.cpp's typeChar accepts.
    static void typeChar(Window& w, uint32_t ch);
    // The focused widget accepts text (it has a caret: Widget::caretRect) and where the caret is (window DIPs).
    static bool caretRect(Window& w, Rect* out);
    // Frames: a window needs one (invalidate()), the wall time in ms the frame clock uses (frame::realNow()).
    static void requestFrame(Window& w);
    // The window the user works in: the topmost shown one, nullptr before any.
    static Window* activeWindow();
    // The canvas view of a window (STCanvasView, a UIView*); the pieces add recognizers and subviews to it.
    static UIView* view(Window& w);
    // The window's controllers (created by W with the window; non-null while it exists). The test app injects input through them.
    static TouchController* touch(Window& w);
    static KeyboardController* keyboard(Window& w);
    // Keyboard overlap and the device's safe area changed (set by K and W): content insets in DIPs, see Window.h.
    static void setKeyboardInset(Window& w, float bottomDip);
};

// ---- T: touch ----------------------------------------------------------------------------------------------------------
enum class TouchPhase { Began, Moved, Ended, Cancelled };

class TouchController {
public:
    TouchController(Window& window, UIView* view);
    ~TouchController();
    // From STCanvasView's touchesBegan:withEvent: etc. (all four, with the same arguments). Finger, Pencil and an
    // indirect pointer (a mouse / trackpad click) arrive here; the controller tells them apart by UITouch.type.
    void touchesBegan(NSSet<UITouch*>* touches, UIEvent* event);
    void touchesMoved(NSSet<UITouch*>* touches, UIEvent* event);
    void touchesEnded(NSSet<UITouch*>* touches, UIEvent* event);
    void touchesCancelled(NSSet<UITouch*>* touches, UIEvent* event);
    // Adds the recognizers that need one (UIHoverGestureRecognizer for the pointer, a UIPanGestureRecognizer for
    // trackpad / mouse-wheel scrolling with allowedScrollTypesMask = all, a two-finger tap). Called once.
    void installRecognizers();
    // Called by the window before each frame is painted (ms, frame::now()): a fling steps here. True while it needs more.
    bool tick(double nowMs);
    // Input that did not come from UIKit (the test app's script; same code path as a real touch). `id` separates
    // fingers (0 = the first). Points in window DIPs, time in ms.
    void inject(TouchPhase phase, Point p, double nowMs, int id = 0);
    void injectTwoFingerTap(Point p, double nowMs);
    void injectScroll(Point p, float dyDip, float dxDip, double nowMs);   // a trackpad scroll in DIPs
};

// ---- K: keyboard -------------------------------------------------------------------------------------------------------
class KeyboardController {
public:
    KeyboardController(Window& window, UIView* canvas);
    ~KeyboardController();
    // Hardware keys (STCanvasView and the text input view forward their pressesBegan:/Ended:/Changed:/Cancelled:).
    // True: the controller took the whole set (do not call super).
    bool pressesBegan(NSSet<UIPress*>* presses, UIEvent* event);
    bool pressesEnded(NSSet<UIPress*>* presses, UIEvent* event);
    bool pressesCancelled(NSSet<UIPress*>* presses, UIEvent* event);
    // The window painted a frame, or a key / char was typed: look at the focused widget, show / hide the on-screen
    // keyboard (the UITextInput view becomes / resigns first responder) and tell the system where the caret is.
    void sync();
    // The window lost / got the activation: resign the text input, forget the keys that are down.
    void deactivate();
    // Dev: simulated hardware key (Window::simulateKey equivalent for the test script).
    void injectKey(const KeyEvent& e);
};

// ---- D: files dropped from other apps (Drop_uikit.mm; PLAN.md P9.3) -----------------------------------------------------
// A UIDropInteraction on each window's canvas view (W installs it). Audio files, folders and playlist files dragged from
// Files, Slide Over or another app: while the drag hovers, Window::onFilesDragOver gets placeholder paths named after the
// items (UIKit hands over the files themselves only on the drop), and the drop proposes a copy. On the drop each item is
// copied into <appData>/Dropped/<time>/ (the system's own copy of an item goes away when its load returns) and
// Window::onFilesDropped gets the copies' paths at the drop point. A window without onFilesDropped refuses drops.
void installFileDrop(Window& w, UIView* canvas);
// Dev / CI: the second half of a drop for files already on disk: copied the same way, then onFilesDropped at windowPos.
void dropFiles(Window& w, const std::vector<std::wstring>& paths, Point windowPos);

// The ⌘ shortcuts the iPad's ⌘-hold overlay lists (play / pause, search, next / previous, like, ...) as UIKeyCommands whose
// action is `@selector(stKeyCommand:)`, to be returned from STRootViewController's -keyCommands (W), and the handler that
// the root view controller's -stKeyCommand: calls: it feeds the key as a KeyEvent to Access::activeWindow().
NSArray<UIKeyCommand*>* mainKeyCommands();
void performKeyCommand(UIKeyCommand* command);

// ---- P: platform state ------------------------------------------------------------------------------------------------
// Written by W / T / K, read by ui::sys (Platform_uikit.mm).
namespace sys {
void setModifiers(bool ctrl, bool shift, bool alt);    // as of the latest input event
void setButtons(unsigned mask);                        // bit n: button n held (1 left, 2 middle, 3 right)
void noteInput(bool touch);                            // the latest input was a finger / Pencil (true) or a pointer / keys
void setLayoutChar(UINT vk, bool shift, wchar_t ch);   // optional: a key's character on the current layout (US table by default)
void notifySystemAppearanceChanged();             // (P) the interface style changed: W calls it from traitCollectionDidChange:
} // namespace sys

// ---- W: the UIKit side an app needs --------------------------------------------------------------------------------------
// The UIView every Window's canvas view is added to (frame = its bounds, flexible size). An app sets it once before the
// first Window::show(): usually STRootViewController's view. Canvas views stack in the order the windows are shown.
void setHostView(UIView* host);
// Dev (--window-size WxH, docs/ipad/PLAN.md P9.2): the host view becomes a W x H point box at the root view's top-left
// instead of filling it, so CI takes screenshots of smaller iPads on one simulator. Before the root view controller loads.
void setDevHostSize(float widthPt, float heightPt);

} // namespace st::ui::uikit

// The root view controller the app puts in its UIWindow: a plain full-screen view that is the host view, the status bar style
// (light content on dark themes), `prefersHomeIndicatorAutoHidden` while the active window is full screen (Window::
// setFullscreen) and `-keyCommands` / `-stKeyCommand:` (K's list). Rotation: all orientations on iPad. (W)
@interface STRootViewController : UIViewController
// Calls uikit::setHostView(self.view) in -viewDidLoad (or the dev box of setDevHostSize).
- (void)stKeyCommand:(UIKeyCommand*)command;
@end

#endif
