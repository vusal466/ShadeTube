// ui_gallery (docs/ipad/PLAN.md P5; docs/ipad/P5-CONTRACT.md piece E): the widget gallery of uiport_test in a real UIKit app,
// on the UIKit ui::Window (STRootViewController hosts the window's canvas view).
//
//   ui_gallery                     shows the gallery (touch it, use a keyboard / trackpad)
//   ui_gallery --script <dir>      drives itself with uikit::Access (touch, keyboard, trackpad scroll), checks the results
//                                  line by line (`  ok    <what>` / `  FAIL  <what>`), saves a PNG per step into <dir>
//                                  (Window::renderToPng) and ends the app with `ui_gallery: all passed` or `ui_gallery:
//                                  FAILED: <n>` (exit status 0 / 1; `FAILED: timeout` after a 90 s watchdog, status 2).
//
// The gallery: buttons (a click counter), a search field, a slider, a toast and a dialog button, and a list of 200 rows
// in a ScrollView whose rows open a context menu on right click / long press.
#import <UIKit/UIKit.h>

#include "core/Dispatcher.h"
#include "core/GlibRunLoop_ios.h"
#include "core/Utf.h"
#include "gfx/Device.h"
#include "gfx/Text.h"
#include "gfx/Theme.h"
#include "ui/Anim.h"
#include "ui/Controls.h"
#include "ui/Layout.h"
#include "ui/Popups.h"
#include "ui/TextBox.h"
#include "ui/Window.h"
#include "ui/WindowUikit.h"

#include <unistd.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <filesystem>
#include <functional>
#include <memory>
#include <string>
#include <system_error>
#include <thread>
#include <vector>

// Inside st::ui (not a using-directive at file scope): MacTypes.h declares a global ::Point and ::Rect.
namespace st::ui::galleryapp {

namespace fs = std::filesystem;
namespace uk = st::ui::uikit;
using uk::TouchPhase;

constexpr int kRows = 200;

class Gallery;

// ---- the widgets the script needs accessors of ---------------------------------------------------------------------------

// One row of the list: takes the press (a tap selects it), a right click / long press opens the context menu.
class SongRow : public Widget {
public:
    SongRow(Gallery* owner, int index);
    int index() const { return index_; }
    void setSelected(bool on) {
        selected_ = on;
        invalidate();
    }
    float preferredHeight(float) override { return 48.f; }
    void paint(Canvas& c) override {
        const Rect r = rect();
        const auto& col = gfx::colors();
        const float radius = gfx::radii().surface;
        if (selected_) c.fillRounded(r, radius, col.overlaySelected);
        else if (pressed()) c.fillRounded(r, radius, col.overlayPressed);
        else if (hovered()) c.fillRounded(r, radius, col.overlayHover);
        c.text(label_, {r.x + 16, r.y, r.w - 32, r.h}, col.fgPrimary, gfx::VAlign::Center);
    }
    bool onMouseDown(const MouseEvent& e) override;
    void onMouseUp(const MouseEvent& e) override;

private:
    Gallery* owner_;
    int index_;
    bool selected_ = false;
    gfx::Text label_;
};

class Gallery : public Widget {
public:
    Gallery() {
        title_ = add<Label>(L"Electra · ui_gallery", gfx::type::title);
        counterBtn_ = add<Button>(ButtonKind::Primary, L"Say", "plus");
        counterBtn_->onClick = [this] {
            ++clicks_;
            counterLabel_->setText(L"Tıklama: " + std::to_wstring(clicks_));
        };
        resetBtn_ = add<Button>(ButtonKind::Secondary, L"Sıfırla", "shuffle");
        resetBtn_->onClick = [this] {
            clicks_ = 0;
            counterLabel_->setText(L"Tıklama: 0");
        };
        heartBtn_ = add<Button>(ButtonKind::Icon, L"", "heart");
        chipBtn_ = add<Button>(ButtonKind::Chip, L"Rock");
        chipBtn_->onClick = [this] { chipBtn_->setActive(!chipBtn_->active()); };
        counterLabel_ = add<Label>(L"Tıklama: 0", gfx::type::bodyRegular, Tone::Secondary);
        field_ = add<TextBox>(TextBox::Look::Search, L"Ara: şarkı, sanatçı, albüm");
        slider_ = add<Slider>(Slider::Look::Plain);
        slider_->touchDrag = true;   // a press on it keeps the touch: the finger drags it instead of scrolling
        slider_->setValue(0.2f);
        slider_->onScrub = [this](float v) { sliderChanged(v); };
        slider_->onCommit = [this](float v) { sliderChanged(v); };
        sliderLabel_ = add<Label>(L"Değer: 20 %", gfx::type::monoMeta, Tone::Secondary);
        toastBtn_ = add<Button>(ButtonKind::Secondary, L"Bildirim", "queue");
        toastBtn_->onClick = [this] { showToast(); };
        dialogBtn_ = add<Button>(ButtonKind::Secondary, L"İletişim kutusu", "playlist");
        dialogBtn_->onClick = [this] { openDialog(); };
        statusLabel_ = add<Label>(L"Son işlem: -", gfx::type::secondary, Tone::Tertiary);
        list_ = add<ScrollView>();
        auto* column = list_->setContent<Column>(2.f);
        for (int i = 0; i < kRows; ++i) rows_.push_back(column->add<SongRow>(this, i));
    }

    // ---- accessors for the script
    Button* counterButton() const { return counterBtn_; }
    Button* toastButton() const { return toastBtn_; }
    Button* dialogButton() const { return dialogBtn_; }
    Label* counterLabel() const { return counterLabel_; }
    TextBox* field() const { return field_; }
    Slider* slider() const { return slider_; }
    ScrollView* list() const { return list_; }
    const std::vector<SongRow*>& rows() const { return rows_; }
    int clicks() const { return clicks_; }
    int rowTaps() const { return rowTaps_; }
    int selectedRow() const { return selectedRow_; }
    bool menuOpen() const { return menu_ != nullptr; }
    int menuRow() const { return menuRow_; }
    void closeMenu() {
        if (menu_) menu_->close();   // onClosed clears menu_
    }
    bool dialogOpen() const { return dialogOpen_; }
    bool dialogConfirmed() const { return dialogConfirmed_; }
    Button* dialogConfirmButton() const { return dialogConfirm_; }
    int toastActions() const { return toastActions_; }

    // ---- called by the rows
    void rowTapped(int index) {
        ++rowTaps_;
        if (selectedRow_ >= 0 && selectedRow_ < static_cast<int>(rows_.size())) rows_[selectedRow_]->setSelected(false);
        selectedRow_ = index;
        rows_[index]->setSelected(true);
        status(L"Satır seçildi: " + std::to_wstring(index + 1));
    }
    void openRowMenu(int index, Point at) {
        Window* w = window();
        if (!w) return;
        auto item = [this](const wchar_t* label, const char* icon, const wchar_t* done, bool destructive = false) {
            MenuItem m;
            m.label = label;
            m.icon = icon;
            m.destructive = destructive;
            const std::wstring text = done;
            m.action = [this, text] { status(text); };
            return m;
        };
        std::vector<MenuItem> items;
        items.push_back(item(L"Çal", "play", L"Menü: Çal"));
        items.push_back(item(L"Sıraya ekle", "plus", L"Menü: Sıraya ekle"));
        items.push_back(MenuItem::sep());
        items.push_back(item(L"Kaldır", "trash", L"Menü: Kaldır", true));
        menu_ = Menu::open(w, at, std::move(items));
        if (menu_) {
            menuRow_ = index;
            menu_->onClosed = [this] { menu_ = nullptr; };
        }
    }

    void layout() override {
        const Rect r = rect();
        Window::Insets in{};
        if (Window* w = window()) in = w->contentInsets();
        const float pad = 20;
        const float x = pad + in.left;
        const float w = std::max(120.f, r.w - 2 * pad - in.left - in.right);
        float y = 12 + in.top;
        title_->setRect({x, y, w, 36});
        y += 44;
        float bx = x;
        for (Button* b : {counterBtn_, resetBtn_, heartBtn_, chipBtn_}) {
            const float bw = b == heartBtn_ ? 40.f : b->naturalWidth();
            b->setRect({bx, y, bw, 40});
            bx += bw + 10;
        }
        y += 48;
        counterLabel_->setRect({x, y, w, 24});
        y += 30;
        field_->setRect({x, y, w, 48});
        y += 58;
        slider_->setRect({x, y, std::max(60.f, w - 130), 28});
        sliderLabel_->setRect({x + std::max(60.f, w - 130) + 16, y, 114, 28});
        y += 40;
        toastBtn_->setRect({x, y, toastBtn_->naturalWidth(), 40});
        dialogBtn_->setRect({x + toastBtn_->naturalWidth() + 10, y, dialogBtn_->naturalWidth(), 40});
        y += 48;
        statusLabel_->setRect({x, y, w, 24});
        y += 30;
        list_->setRect({x, y, w, std::max(100.f, r.h - in.bottom - 12 - y)});
    }
    void paint(Canvas& c) override {
        c.fillRect(rect(), c.surface());
        paintChildren(c);
    }

private:
    void status(const std::wstring& text) { statusLabel_->setText(L"Son işlem: " + text); }
    void sliderChanged(float v) { sliderLabel_->setText(L"Değer: " + std::to_wstring(static_cast<int>(std::lround(v * 100))) + L" %"); }
    void showToast() {
        Window* w = window();
        if (!w) return;
        Toasts::show(w, L"Çalma listesine eklendi: Yol şarkıları", ToastKind::Success, L"Geri al", [this] {
            ++toastActions_;
            status(L"Bildirim: Geri al");
        });
    }
    void openDialog() {
        Window* w = window();
        if (!w) return;
        Dialog* d = Dialog::open(w, L"Çalma listesi silinsin mi?",
                                 L"“Yol şarkıları” kalıcı olarak silinecek. Bu işlem geri alınamaz.");
        if (!d) return;
        dialogOpen_ = true;
        dialogConfirmed_ = false;
        d->addButton(L"Vazgeç", ButtonKind::Ghost, [] {});
        dialogConfirm_ = d->addButton(L"Sil", ButtonKind::Secondary, [this] {
            dialogConfirmed_ = true;
            status(L"İletişim kutusu: Sil");
        });
        dialogConfirm_->setDestructive(true);
        d->onClosed = [this] {
            dialogOpen_ = false;
            dialogConfirm_ = nullptr;
        };
    }

    Label *title_ = nullptr, *counterLabel_ = nullptr, *sliderLabel_ = nullptr, *statusLabel_ = nullptr;
    Button *counterBtn_ = nullptr, *resetBtn_ = nullptr, *heartBtn_ = nullptr, *chipBtn_ = nullptr;
    Button *toastBtn_ = nullptr, *dialogBtn_ = nullptr, *dialogConfirm_ = nullptr;
    TextBox* field_ = nullptr;
    Slider* slider_ = nullptr;
    ScrollView* list_ = nullptr;
    std::vector<SongRow*> rows_;
    Menu* menu_ = nullptr;
    int clicks_ = 0, rowTaps_ = 0, selectedRow_ = -1, menuRow_ = -1, toastActions_ = 0;
    bool dialogOpen_ = false, dialogConfirmed_ = false;
};

SongRow::SongRow(Gallery* owner, int index)
    : owner_(owner),
      index_(index),
      label_(std::to_wstring(index + 1) + L".  Şarkı adı " + std::to_wstring(index + 1) + L" — Sanatçı",
             gfx::type::bodyRegular) {}

bool SongRow::onMouseDown(const MouseEvent& e) {
    if (e.button == MouseButton::Right) {   // a right click, a long press (a trackpad's secondary click, two-finger tap)
        owner_->openRowMenu(index_, e.windowPos);
        return false;
    }
    return e.button == MouseButton::Left;   // takes the press; a pan that starts releases it without a click
}

void SongRow::onMouseUp(const MouseEvent& e) {
    if (hovered() && rect().contains(e.pos)) owner_->rowTapped(index_);
}

// ---- the app -----------------------------------------------------------------------------------------------------------------

struct Next {
    int ms;       // until the next call
    bool again;   // true: this step is called again (it polls or has phases), false: the next step follows
};
Next go(int ms = 300) { return {ms, false}; }
Next wait(int ms) { return {ms, true}; }

struct Step {
    std::string name;
    std::function<Next(double elapsedMs)> fn;   // elapsedMs since the step's first call
};

struct App {
    std::unique_ptr<Window> window;
    Gallery* gallery = nullptr;   // owned by the window
    bool script = false, framePainted = false;
    fs::path shots;
    int failures = 0, shotNo = 0;
    std::vector<Step> steps;
    size_t cur = 0;
    bool entered = false;
    double stepStart = 0;
} g;

int g_argc = 0;
char** g_argv = nullptr;

std::string fmt(const char* f, ...) __attribute__((format(printf, 1, 2)));
std::string fmt(const char* f, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, f);
    std::vsnprintf(buf, sizeof buf, f, ap);
    va_end(ap);
    return buf;
}

void check(bool ok, const std::string& what) {
    if (ok) {
        std::printf("  ok    %s\n", what.c_str());
    } else {
        std::printf("  FAIL  %s\n", what.c_str());
        ++g.failures;
    }
    std::fflush(stdout);
}

void shot(const std::string& name) {
    ++g.shotNo;
    const fs::path p = g.shots / ("step-" + std::to_string(g.shotNo) + "-" + name + ".png");
    bool ok = false;
    try {
        ok = g.window->renderToPng(toWide(p.string()));
    } catch (const std::exception& e) {
        std::printf("  (renderToPng threw: %s)\n", e.what());
    }
    std::error_code ec;
    const auto size = ok ? fs::file_size(p, ec) : 0;
    std::printf("  shot  %s\n", p.string().c_str());
    check(ok && !ec && size > 1000, "screenshot " + p.filename().string() + " written");
}

uk::TouchController* touch() { return g.window ? uk::Access::touch(*g.window) : nullptr; }
void inj(TouchPhase ph, Point p) {
    if (auto* t = touch()) t->inject(ph, p, frame::realNow());
}
Rect winRect(Widget* w) { return w->toWindow(w->rect()); }
Point mid(const Rect& r) { return {r.cx(), r.cy()}; }

// A tap on the point `where()` gives (asked when the tap starts: the layout may have moved), then `then()` after a moment.
void addTap(const char* name, std::function<Point()> where, std::function<void()> then) {
    g.steps.push_back({name, [where = std::move(where), then = std::move(then), ph = 0, p = Point{}](double) mutable -> Next {
                           if (ph == 0) {
                               p = where();
                               inj(TouchPhase::Began, p);
                               ph = 1;
                               return wait(70);
                           }
                           if (ph == 1) {
                               inj(TouchPhase::Ended, p);
                               ph = 2;
                               return wait(300);
                           }
                           then();
                           return go(200);
                       }});
}

void add(const char* name, std::function<Next(double)> fn) { g.steps.push_back({name, std::move(fn)}); }

// The visible row nearest the middle of the list.
SongRow* rowNearMiddle() {
    const Rect lr = winRect(g.gallery->list());
    SongRow* best = nullptr;
    float bestD = 1e9f;
    for (SongRow* r : g.gallery->rows()) {
        const Rect rr = winRect(r);
        if (rr.y < lr.y + 4 || rr.bottom() > lr.bottom() - 4) continue;
        const float d = std::abs(rr.cy() - lr.cy());
        if (d < bestD) {
            bestD = d;
            best = r;
        }
    }
    return best;
}

void buildScript() {
    // 0. the first frame
    add("first frame", [](double el) -> Next {
        // Window::onFramePainted (set in startGallery) fires after each frame the window drew.
        if (!g.framePainted && el < 4000) return wait(100);
        check(g.framePainted, "the first frame was painted (Window::onFramePainted)");
        check(touch() != nullptr && uk::Access::keyboard(*g.window) != nullptr, "touch and keyboard controllers exist");
        const Rect c = g.window->clientRect();
        std::printf("  window %.0f x %.0f DIP, scale %.2f, zoom %.2f\n", c.w, c.h, g.window->scale(), g.window->zoom());
        const Rect lr = winRect(g.gallery->list());
        check(lr.h > 150 && lr.w > 200, fmt("the list has room (%.0f x %.0f DIP at y %.0f)", lr.w, lr.h, lr.y));
        shot("initial");
        return go();
    });

    // (a) tap the click-counter button twice
    addTap("tap the counter button (1)", [] { return mid(winRect(g.gallery->counterButton())); }, [] {
        check(g.gallery->clicks() == 1, fmt("a tap on the counter button counts: %d (want 1)", g.gallery->clicks()));
    });
    addTap("tap the counter button (2)", [] { return mid(winRect(g.gallery->counterButton())); }, [] {
        check(g.gallery->clicks() == 2, fmt("a second tap counts: %d (want 2)", g.gallery->clicks()));
        check(g.gallery->counterLabel()->text() == L"Tıklama: 2", "the counter label shows 2");
        shot("tap-counter");
    });

    // a short tap while the main thread is busy past the long-press time: its lift comes late, and it is still a tap
    // (run 50732984485: the dialog's button took it for a press and hold)
    add("tap the counter while the app is busy", [ph = 0](double) mutable -> Next {
        if (ph == 0) {
            ph = 1;
            const Point p = mid(winRect(g.gallery->counterButton()));
            inj(TouchPhase::Began, p);
            Dispatcher::postDelayed(std::chrono::milliseconds(70), [p] { inj(TouchPhase::Ended, p); });
            usleep(700000);
            return wait(500);
        }
        check(g.gallery->clicks() == 3, fmt("a tap during a 0.7 s stall counts: %d (want 3)", g.gallery->clicks()));
        return go(100);
    });
    // press and hold: no click, and the button does not stay drawn pressed; a slider stays with the finger
    add("press and hold on the counter button", [ph = 0, p = Point{}](double) mutable -> Next {
        Button* b = g.gallery->counterButton();
        if (ph == 0) {
            p = mid(winRect(b));
            inj(TouchPhase::Began, p);
            ph = 1;
            return wait(900);
        }
        if (ph == 1) {
            inj(TouchPhase::Ended, p);
            ph = 2;
            return wait(500);
        }
        check(g.gallery->clicks() == 3, fmt("a press and hold is not a click: %d (want 3)", g.gallery->clicks()));
        check(!b->drawnPressed(), "the button is not left drawn pressed");
        return go(100);
    });

    // (b) a swipe on the list, several Moved samples, a lift while the finger still moves; then the fling
    add("swipe-scroll the list", [ph = 0, before = 0.f, lift = 0.f, v1 = 0.f, v2 = 0.f, taps0 = 0, a = Point{}, b = Point{}](double) mutable -> Next {
        constexpr int kMoves = 12;
        ScrollView* list = g.gallery->list();
        if (ph == 0) {
            const Rect lr = winRect(list);
            const float dist = std::min(lr.h * 0.7f, 460.f);
            a = {lr.cx(), lr.bottom() - lr.h * 0.15f};
            b = {a.x, a.y - dist};
            before = list->scrollY();
            taps0 = g.gallery->rowTaps();
            inj(TouchPhase::Began, a);
            ph = 1;
            return wait(16);
        }
        if (ph <= kMoves) {
            const float f = static_cast<float>(ph) / kMoves;
            inj(TouchPhase::Moved, {a.x, a.y + (b.y - a.y) * f});
            ++ph;
            return wait(16);
        }
        if (ph == kMoves + 1) {
            inj(TouchPhase::Ended, b);
            lift = list->scrollY();
            ph = kMoves + 2;
            return wait(60);
        }
        if (ph == kMoves + 2) {
            v1 = list->scrollY();
            ph = kMoves + 3;
            return wait(140);
        }
        if (ph == kMoves + 3) {
            v2 = list->scrollY();
            ph = kMoves + 4;
            return wait(250);
        }
        const float v3 = list->scrollY();
        std::printf("  scroll offset: before %.1f, at the lift %.1f, +60 ms %.1f, +200 ms %.1f, +450 ms %.1f\n", before, lift,
                    v1, v2, v3);
        check(lift > before + 100, fmt("the swipe scrolled the list (%.0f -> %.0f DIP)", before, lift));
        // +60 ms may fall before the fling's first frame on a busy runner (run 48234345052: +0.3 DIP, then +164): the
        // list must not go back, and must have moved on by +200 ms and again by +450 ms.
        check(v1 >= lift && v2 > lift + 0.5f && v3 > v2 + 0.5f, "the list keeps moving after the lift (inertial fling)");
        check(g.gallery->rowTaps() == taps0, "the swipe did not click the row under the finger");
        return go(100);
    });
    add("let the fling settle", [last = -1.f, still = 0](double el) mutable -> Next {
        const float v = g.gallery->list()->scrollY();
        still = std::abs(v - last) < 0.5f ? still + 1 : 0;
        last = v;
        if (still < 2 && el < 8000) return wait(120);
        std::printf("  the list rests at %.0f DIP after %.1f s\n", v, el / 1000.0);
        shot("swipe");
        return go(100);
    });

    // (c) press and hold on a row for 0.6 s: the context menu
    add("press and hold on a row", [ph = 0, p = Point{}, row = static_cast<SongRow*>(nullptr)](double el) mutable -> Next {
        if (ph == 0) {
            row = rowNearMiddle();
            check(row != nullptr, "a row is visible in the middle of the list");
            if (!row) return go();
            p = mid(winRect(row));
            inj(TouchPhase::Began, p);
            ph = 1;
            return wait(150);
        }
        if (ph == 1) {
            if (el < 600) {
                inj(TouchPhase::Moved, p);   // the finger rests (a sample without movement)
                return wait(100);
            }
            check(g.gallery->menuOpen(), "the context menu opened after the press and hold");
            check(g.gallery->menuRow() == row->index(),
                  fmt("the menu belongs to the pressed row (%d, pressed %d)", g.gallery->menuRow(), row->index()));
            shot("long-press-menu");
            inj(TouchPhase::Ended, p);
            ph = 2;
            return wait(300);
        }
        if (ph == 2) {
            g.gallery->closeMenu();
            ph = 3;
            return wait(400);
        }
        check(!g.gallery->menuOpen(), "the menu is closed again");
        return go(100);
    });

    // (d) tap the text box, type text, a Backspace
    add("type into the text box", [ph = 0, p = Point{}](double) mutable -> Next {
        TextBox* field = g.gallery->field();
        if (ph == 0) {
            p = mid(winRect(field));
            inj(TouchPhase::Began, p);
            ph = 1;
            return wait(70);
        }
        if (ph == 1) {
            inj(TouchPhase::Ended, p);
            ph = 2;
            return wait(400);
        }
        if (ph == 2) {
            check(g.window->focusedWidget() == field, "a tap on the text box focuses it");
            Rect caret{};
            check(uk::Access::caretRect(*g.window, &caret) && caret.h > 0,
                  fmt("the focused box has a caret (window y %.0f, h %.0f)", caret.y, caret.h));
            g.window->simulateText(L"merhaba ğüş");
            ph = 3;
            return wait(300);
        }
        if (ph == 3) {
            check(field->text() == L"merhaba ğüş", "the typed text is in the box: " + toUtf8(field->text()));
            if (auto* kb = uk::Access::keyboard(*g.window)) {
                KeyEvent back;
                back.vk = VK_BACK;
                kb->injectKey(back);
            }
            ph = 4;
            return wait(300);
        }
        check(field->text() == L"merhaba ğü", "Backspace removed the last letter: " + toUtf8(field->text()));
        shot("text");
        return go(100);
    });

    // (e) drag the slider
    add("drag the slider", [ph = 0, a = Point{}, b = Point{}, before = 0.f, listBefore = 0.f](double) mutable -> Next {
        constexpr int kMoves = 8;
        Slider* s = g.gallery->slider();
        if (ph == 0) {
            const Rect sr = winRect(s);
            a = {sr.x + sr.w * 0.1f, sr.cy()};
            b = {sr.x + sr.w * 0.8f, sr.cy()};
            before = s->value();
            listBefore = g.gallery->list()->scrollY();
            inj(TouchPhase::Began, a);
            ph = 1;
            return wait(60);
        }
        if (ph <= kMoves) {
            const float f = static_cast<float>(ph) / kMoves;
            inj(TouchPhase::Moved, {a.x + (b.x - a.x) * f, a.y});
            if (ph == kMoves / 2) check(s->dragging(), "the slider is being dragged mid-way (it kept the touch)");
            ++ph;
            return wait(16);
        }
        if (ph == kMoves + 1) {
            inj(TouchPhase::Ended, b);
            ph = kMoves + 2;
            return wait(300);
        }
        check(s->value() > 0.65f && s->value() < 0.9f,
              fmt("the slider moved: %.2f -> %.2f (finger ended at 0.80)", before, s->value()));
        check(!s->dragging(), "the drag ended with the lift");
        check(g.gallery->list()->scrollY() == listBefore, "the list did not scroll during the drag");
        shot("slider");
        return go(100);
    });
    // a finger that rests on the slider past the long-press time still has it: it moves on, and the lift ends the drag
    add("hold the slider, then drag it", [ph = 0, r = Rect{}](double) mutable -> Next {
        Slider* s = g.gallery->slider();
        if (ph == 0) {
            r = winRect(s);
            inj(TouchPhase::Began, {r.x + r.w * 0.3f, r.cy()});
            ph = 1;
            return wait(900);
        }
        if (ph == 1) {
            check(s->dragging(), "the resting finger still has the slider");
            inj(TouchPhase::Moved, {r.x + r.w * 0.5f, r.cy()});
            ph = 2;
            return wait(60);
        }
        if (ph == 2) {
            inj(TouchPhase::Ended, {r.x + r.w * 0.5f, r.cy()});
            ph = 3;
            return wait(300);
        }
        check(!s->dragging() && std::abs(s->value() - 0.5f) < 0.03f,
              fmt("the slider went with the finger after the hold: %.2f (want 0.50)", s->value()));
        return go(100);
    });

    // (f) a trackpad scroll (UIPanGestureRecognizer with scroll types: injectScroll)
    add("trackpad scroll over the list", [ph = 0, p = Point{}, before = 0.f](double) mutable -> Next {
        ScrollView* list = g.gallery->list();
        constexpr int kEvents = 8;
        if (ph == 0) {
            p = mid(winRect(list));
            before = list->scrollY();
        }
        if (ph < kEvents) {
            if (auto* t = touch()) t->injectScroll(p, -40.f, 0.f, frame::realNow());
            ++ph;
            return wait(16);
        }
        if (ph == kEvents) {
            ph = kEvents + 1;
            return wait(500);
        }
        const float after = list->scrollY();
        check(std::abs(after - before) > 20.f,
              fmt("a trackpad scroll moved the list (%.0f -> %.0f DIP, injectScroll dy -40 x 8)", before, after));
        shot("trackpad");
        return go(100);
    });

    // a toast and a dialog, by touch
    addTap("tap the toast button", [] { return mid(winRect(g.gallery->toastButton())); }, [] {
        Toasts* toasts = Toasts::hostOf(g.window.get());
        check(toasts != nullptr && toasts->count() >= 1, "a toast is showing");
        shot("toast");
    });
    addTap("tap the dialog button", [] { return mid(winRect(g.gallery->dialogButton())); }, [] {
        check(g.gallery->dialogOpen(), "the dialog opened");
    });
    add("dialog open", [](double el) -> Next {
        if (el < 500) return wait(100);   // its opening animation
        shot("dialog");
        return go(100);
    });
    addTap("tap the dialog's Sil button",
           [] {
               Button* b = g.gallery->dialogConfirmButton();
               if (!b) {
                   check(false, "the dialog has its confirm button");
                   return Point{1, 1};
               }
               return mid(winRect(b));
           },
           [] {
               check(g.gallery->dialogConfirmed(), "a tap on the dialog's button ran its action");
           });
    add("dialog closed", [](double el) -> Next {
        if (g.gallery->dialogOpen() && el < 1500) return wait(100);
        check(!g.gallery->dialogOpen(), "the dialog closed");
        shot("final");
        return go(100);
    });
}

void finish() {
    std::printf("\n");
    if (g.failures == 0) std::printf("ui_gallery: all passed\n");
    else std::printf("ui_gallery: FAILED: %d\n", g.failures);
    std::fflush(stdout);
    std::fflush(stderr);
    // `simctl launch --console` relays the app's output asynchronously: a process that ends at once loses its last lines.
    usleep(1500000);
    _exit(g.failures == 0 ? 0 : 1);   // the app ends itself: CI must not hang; no teardown that could crash after the verdict
}

void runStep() {
    try {
        if (g.cur >= g.steps.size()) {
            finish();
            return;
        }
        const double now = frame::realNow();
        if (!g.entered) {
            g.entered = true;
            g.stepStart = now;
            std::printf("\n== %s\n", g.steps[g.cur].name.c_str());
            std::fflush(stdout);
        }
        Next n = go();
        try {
            n = g.steps[g.cur].fn(now - g.stepStart);
        } catch (const std::exception& e) {
            check(false, std::string("step threw: ") + e.what());
        } catch (...) {
            check(false, "step threw");
        }
        if (!n.again) {
            ++g.cur;
            g.entered = false;
        }
        Dispatcher::postDelayed(std::chrono::milliseconds(n.ms), [] { runStep(); });
    } catch (const std::exception& e) {
        std::printf("ui_gallery: FAILED: %s\n", e.what());
        std::fflush(stdout);
        _exit(1);
    }
}

void parseArgs(int argc, char** argv) {
    g_argc = argc;
    g_argv = argv;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--script") != 0) continue;
        g.script = true;
        if (i + 1 < argc && argv[i + 1][0] != '-') g.shots = argv[i + 1];
    }
    if (g.script && g.shots.empty()) g.shots = fs::path(NSTemporaryDirectory().UTF8String) / "ui_gallery-shots";
}

// Device, fonts, theme, the GLib loop on UIKit's run loop. False: say why on stdout.
bool initPlatform() {
    try {
        Dispatcher::init();
        glibrunloop::install();
        if (!glibrunloop::installed()) {
            std::printf("ui_gallery: FAILED: the GLib run loop did not install\n");
            return false;
        }
        gfx::Device::get().init();
        gfx::Fonts::init();
        gfx::Theme::get().load(false);
        return true;
    } catch (const std::exception& e) {
        std::printf("ui_gallery: FAILED: init: %s\n", e.what());
        return false;
    }
}

// After the root view controller's view is loaded (it is the host view of the canvas views).
void startGallery() {
    try {
        WindowOptions o;
        o.title = L"ui_gallery";
        o.width = 1024;
        o.height = 768;
        o.minWidth = 400;
        o.minHeight = 300;
        o.customChrome = false;
        g.window = std::make_unique<Window>(o);
        auto root = std::make_unique<Gallery>();
        g.gallery = root.get();
        g.window->onFramePainted = [](double) { g.framePainted = true; };
        g.window->onInsetsChanged = [] {
            if (g.gallery) g.gallery->requestLayout();
        };
        g.window->setRoot(std::move(root));
        g.window->show();
        std::printf("ui_gallery: window shown%s\n", g.script ? " (script)" : "");
        std::fflush(stdout);
        if (!g.script) return;

        std::error_code ec;
        fs::create_directories(g.shots, ec);
        std::printf("ui_gallery: screenshots go to %s\n", g.shots.string().c_str());
        std::fflush(stdout);
        // The watchdog: CI must never hang.
        std::thread([] {
            std::this_thread::sleep_for(std::chrono::seconds(90));
            std::printf("ui_gallery: FAILED: timeout (step %zu of %zu)\n", g.cur + 1, g.steps.size());
            std::fflush(stdout);
            _exit(2);
        }).detach();
        buildScript();
        Dispatcher::postDelayed(std::chrono::milliseconds(300), [] { runStep(); });
    } catch (const std::exception& e) {
        std::printf("ui_gallery: FAILED: %s\n", e.what());
        std::fflush(stdout);
        _exit(1);
    }
}

} // namespace st::ui::galleryapp

@interface GalleryAppDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow* window;
@end

@implementation GalleryAppDelegate
- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
    if (!st::ui::galleryapp::initPlatform()) {
        std::fflush(stdout);
        _exit(1);
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
#pragma clang diagnostic pop
    STRootViewController* root = [[STRootViewController alloc] init];
    self.window.rootViewController = root;
    [self.window makeKeyAndVisible];
    [root loadViewIfNeeded];   // viewDidLoad sets the host view of the canvas views (uikit::setHostView)
    st::ui::galleryapp::startGallery();
    return YES;
}
@end

int main(int argc, char* argv[]) {
    @autoreleasepool {
        std::setvbuf(stdout, nullptr, _IONBF, 0);
        st::ui::galleryapp::parseArgs(argc, argv);
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([GalleryAppDelegate class]));
    }
}
