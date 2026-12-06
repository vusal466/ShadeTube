// gfx_test: the drawing stack on iPadOS, without a window (docs/ipad/PLAN.md P4; docs/DEVELOPMENT.md 3.96). Run inside
// the iPad simulator (simctl spawn): text layouts of the bundled fonts (the first two sections are uiport_test's, whose
// expectations are DirectWrite's), an Offscreen canvas, every icon of assets/icons through lunasvg, the colored and
// recolored logo, a PNG decode. Contact sheets go to <out dir> to look at.
//
//   gfx_test <assets dir> <out dir>        FONTCONFIG_FILE = assets/ios/fonts.conf
#include "core/Utf.h"
#include "gfx/Bitmap.h"
#include "gfx/Canvas.h"
#include "gfx/Device.h"
#include "gfx/Icons.h"
#include "gfx/ImageDecode.h"
#include "gfx/Text.h"
#include "gfx/Theme.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

using namespace st;
using st::gfx::Canvas;
using st::gfx::Color;
namespace fs = std::filesystem;

namespace {

int g_failures = 0;

#define CHECK(cond)                                                                       \
    do {                                                                                  \
        if (cond) {                                                                       \
            std::printf("  ok    %s\n", #cond);                                           \
        } else {                                                                          \
            std::printf("  FAIL  %s  (line %d)\n", #cond, __LINE__);                      \
            ++g_failures;                                                                 \
        }                                                                                 \
    } while (0)

fs::path g_dir;
bool g_keep = true;


void testText() {
    std::printf("\n== text\n");
    const auto line = gfx::makeLayout(L"Merhaba dünya — Şarkılar", gfx::type::body, 1000.f);
    CHECK(line);
    const auto m = gfx::textMetrics(line.Get());
    std::printf("  body: %.2f x %.2f\n", m.width, m.height);
    CHECK(m.width > 100 && m.width < 260);
    CHECK(std::abs(m.height - 14 * 1.3f) < 1.5f);   // one line of the style's line height
    CHECK(m.lineCount == 1);

    const auto big = gfx::makeLayout(L"Kesfet", gfx::type::displayM, 1000.f);
    const auto bm = gfx::textMetrics(big.Get());
    std::printf("  displayM: %.2f x %.2f\n", bm.width, bm.height);
    CHECK(std::abs(bm.height - 56) < 3);

    // Trimming and wrapping as DirectWrite does them (its numbers, measured on Windows, are the expectations; a
    // sheet of the cases is drawn too): a trimmed line measures its trimmed run, a word longer than a wrapped line
    // is trimmed (not broken), a clamped paragraph keeps its natural line breaks and puts "..." at the last one.
    struct Case {
        const char* name;
        std::wstring text;
        float width;
        bool wrap, ellipsis;
        int maxLines;
        float w, ws, h;   // DirectWrite's metrics (width, with trailing whitespace, height)
    };
    const std::wstring words = L"Uzun bir başlık ki bu kutuya hiç sığmayacak kadar uzun";
    const std::wstring longWord = L"Çokuzunbirkelimeburayasığmazdiyedüşünüyorum";
    const Case cases[] = {
        {"trimmed", words, 120, false, true, 0, 109.82f, 109.82f, 18.2f},
        {"overflowing", words, 120, false, false, 0, 372.19f, 372.19f, 18.2f},
        {"one word trimmed", longWord, 120, false, true, 0, 111.10f, 111.10f, 18.2f},
        {"trailing spaces", L"Kısa   ", 120, false, true, 0, 28.83f, 38.82f, 18.2f},
        {"fits", L"Kısa metin", 120, false, true, 0, 71.08f, 71.08f, 18.2f},
        {"wrapped", words, 120, true, true, 0, 114.65f, 117.98f, 72.8f},
        {"two lines", words, 120, true, true, 2, 114.65f, 117.98f, 36.4f},
        {"long word wrapped", L"a " + longWord + L" b", 120, true, true, 0, 111.10f, 111.10f, 54.6f},
        {"newline, one line", L"Bir\nİki satır", 300, false, true, 0, 19.08f, 19.08f, 18.2f},
        {"newline, wrapped", L"Bir\nİki satır", 300, true, true, 0, 49.87f, 49.87f, 36.4f},
    };
    gfx::Offscreen sheet(2 * 440, 2 * 60 * static_cast<int>(std::size(cases)), 2.f);
    Canvas* sc = sheet.begin();
    if (sc) sc->clear(Color::rgb(0x16130F));
    float row = 0;
    for (const Case& k : cases) {
        gfx::TextOptions o;
        o.wrap = k.wrap;
        o.ellipsis = k.ellipsis;
        o.maxLines = k.maxLines;
        const auto l = gfx::makeLayout(k.text, gfx::type::body, k.width, o);
        const auto km = gfx::textMetrics(l.Get());
        const bool same = std::abs(km.width - k.w) < 2.5f &&
                          std::abs(km.widthIncludingTrailingWhitespace - k.ws) < 2.5f && std::abs(km.height - k.h) < 0.5f;
        std::printf("  %s %-18s w %6.2f ws %6.2f h %5.2f  (DirectWrite %6.2f %6.2f %5.2f)\n", same ? "ok  " : "FAIL",
                    k.name, km.width, km.widthIncludingTrailingWhitespace, km.height, k.w, k.ws, k.h);
        g_failures += same ? 0 : 1;
        if (sc) {
            sc->text(toWide(k.name), gfx::type::monoMeta, {8, row + 4, 140, 16}, Color::rgb(0x9A9083));
            sc->strokeRounded({150, row + 4, k.width, k.h}, 0, Color::rgb(0x4A4038));
            sc->pushClip({150, row + 4, 290, 56});
            sc->text(l.Get(), 150, row + 4, Color::rgb(0xF2EDE4));
            sc->popClip();
        }
        row += 60;
    }
    if (sc && sheet.end() && g_keep) {
        gfx::Pixels px;
        if (sheet.pixels(px)) gfx::savePng(px, (g_dir / "text-sheet.png").wstring());
    }
    gfx::Text t(words, gfx::type::body);
    CHECK(!t.isTrimmed(120.f));   // DirectWrite measures the trimmed run, so it never says so
    CHECK(!gfx::Text(L"Kısa", gfx::type::body).isTrimmed(120.f));
    gfx::TextOptions overflow;
    overflow.ellipsis = false;
    CHECK(gfx::Text(words, gfx::type::body, overflow).isTrimmed(120.f));

    // Hit testing: the caret after the 3rd character lies inside, the point there maps back.
    float x = 0, y = 0;
    gfx::hitTestPosition(line.Get(), 3, false, &x, &y);
    bool trailing = false, inside = false;
    const auto hm = gfx::hitTestPoint(line.Get(), x + 0.5f, 5, &trailing, &inside);
    std::printf("  caret at 3: x %.2f -> position %u (trailing %d)\n", x, hm.textPosition, trailing ? 1 : 0);
    CHECK(x > 5 && x < 40);
    CHECK(hm.textPosition + (trailing ? hm.length : 0) == 3 || hm.textPosition == 3);
    const auto boxes = gfx::hitTestRange(line.Get(), 0, 7);
    CHECK(!boxes.empty() && boxes[0].width > 20);
}

void testCanvas() {
    std::printf("\n== canvas\n");
    gfx::Offscreen off(200, 100, 2.f);
    Canvas* c = off.begin();
    CHECK(c != nullptr);
    if (!c) return;
    c->clear(Color::rgb(0x101010));
    // 100 x 50 DIPs at 2 pixels each.
    c->fillRect({4, 4, 20, 20}, Color::rgb(0xFF0000));
    c->fillRounded({28, 4, 30, 20}, 8, Color::rgb(0x00FF00));
    c->icon("play", {64, 4, 20, 20}, Color::rgb(0xFFFFFF));
    c->text(L"Aa", gfx::type::title, {4, 26, 60, 24}, Color::rgb(0xFFFFFF));
    CHECK(off.end());
    gfx::Pixels px;
    CHECK(off.pixels(px));
    CHECK(px.width == 200 && px.height == 100);
    auto at = [&](int x, int y) {
        const uint8_t* p = &px.bgra[static_cast<size_t>(y) * px.stride + static_cast<size_t>(x) * 4];
        return Color{p[2] / 255.f, p[1] / 255.f, p[0] / 255.f, p[3] / 255.f};
    };
    const Color red = at(28, 28), green = at(86, 28), corner = at(57, 9), bg = at(190, 90);
    CHECK(red.r > 0.95f && red.g < 0.05f);
    CHECK(green.g > 0.95f && green.r < 0.05f);
    CHECK(corner.g < 0.5f);   // the rounded corner leaves the background
    CHECK(bg.r < 0.1f && bg.a > 0.99f);
    // The icon put white pixels into its box.
    int lit = 0;
    for (int y = 8; y < 48; ++y)
        for (int x = 128; x < 168; ++x) lit += at(x, y).r > 0.8f;
    CHECK(lit > 50);
    if (g_keep) gfx::savePng(px, (g_dir / "canvas.png").wstring());
}


// The pixels of `off` (white on black) lit by an icon.
int lit(const gfx::Pixels& px) {
    int n = 0;
    for (int y = 0; y < px.height; ++y)
        for (int x = 0; x < px.width; ++x) n += px.bgra[static_cast<size_t>(y) * px.stride + static_cast<size_t>(x) * 4 + 2] > 128;
    return n;
}

void testIcons(const fs::path& assets) {
    std::printf("\n== icons (lunasvg)\n");
    std::vector<std::string> names;
    for (const auto& e : fs::directory_iterator(assets / "icons" / "24"))
        if (e.path().extension() == ".svg") names.push_back(e.path().stem().string());
    std::sort(names.begin(), names.end());
    CHECK(names.size() > 50);
    int empty = 0;
    for (const std::string& name : names) {
        gfx::Offscreen off(48, 48, 2.f);
        Canvas* c = off.begin();
        if (!c) { ++empty; continue; }
        c->clear(Color::rgb(0x000000));
        c->icon(name, {0, 0, 24, 24}, Color::rgb(0xFFFFFF));
        off.end();
        gfx::Pixels px;
        if (!off.pixels(px) || lit(px) < 6) {
            std::printf("  empty icon: %s\n", name.c_str());
            ++empty;
        }
    }
    CHECK(empty == 0);

    // The sheet: every icon at 16, 20 and 24 DIPs on 2x, tinted.
    constexpr int kCell = 30, kCols = 16;
    const int rows = static_cast<int>((names.size() + kCols - 1) / kCols);
    gfx::Offscreen sheet(kCols * kCell * 2, std::max(1, rows) * kCell * 2 * 3, 2.f);
    Canvas* sc = sheet.begin();
    CHECK(sc != nullptr);
    if (sc) {
        sc->clear(Color::rgb(0x16130F));
        for (size_t i = 0; i < names.size(); ++i) {
            const float x = static_cast<float>(i % kCols) * kCell, y = static_cast<float>(i / kCols) * kCell * 3;
            sc->icon(names[i], {x + 3, y + 3, 16, 16}, Color::rgb(0xF2EDE4));
            sc->icon(names[i], {x + 3, y + kCell + 3, 20, 20}, Color::rgb(0xDDFF47));
            sc->icon(names[i], {x + 3, y + 2 * kCell + 3, 24, 24}, Color::rgb(0x9A9083));
        }
        sheet.end();
        gfx::Pixels px;
        if (sheet.pixels(px)) gfx::savePng(px, (g_dir / "gfx-icons.png").wstring());
    }

    // The logo in its own colors, and its accent swapped.
    gfx::Offscreen logo(2 * 200, 2 * 70, 2.f);
    Canvas* lc = logo.begin();
    CHECK(lc != nullptr);
    if (lc) {
        lc->clear(Color::rgb(0x16130F));
        lc->iconColored("logo/logo-mark", {8, 8, 48, 48});
        lc->iconRecolored("logo/logo-mark", {72, 8, 48, 48}, Color::rgb(0xDDFF47), Color::rgb(0xFF5A4D));
        lc->iconRecolored("logo/logo-mark", {136, 8, 48, 48}, Color::rgb(0xDDFF47), Color::rgb(0x4DB8FF));
        logo.end();
        gfx::Pixels px;
        CHECK(logo.pixels(px));
        auto at = [&](int x, int y) {
            const uint8_t* p = &px.bgra[static_cast<size_t>(y) * px.stride + static_cast<size_t>(x) * 4];
            return Color{p[2] / 255.f, p[1] / 255.f, p[0] / 255.f, p[3] / 255.f};
        };
        const Color own = at(2 * 20, 2 * 32), red = at(2 * 84, 2 * 32), blue = at(2 * 148, 2 * 32);
        std::printf("  logo ring pixels: own %.2f %.2f %.2f, red %.2f %.2f %.2f, blue %.2f %.2f %.2f\n", own.r, own.g, own.b,
                    red.r, red.g, red.b, blue.r, blue.g, blue.b);
        CHECK(own.g > 0.8f && own.r > 0.7f && own.b < 0.5f);   // #DDFF47
        CHECK(red.r > 0.8f && red.g < 0.5f);
        CHECK(blue.b > 0.8f && blue.r < 0.5f);
        gfx::savePng(px, (g_dir / "gfx-logo.png").wstring());
    }
    gfx::Icons::clear();
    CHECK(gfx::Icons::count() == 0);
}

// A PNG of the assets (the noise tile) through the image decoder the artwork cache uses.
void testImages(const fs::path& assets) {
    std::printf("\n== images\n");
    std::ifstream in(assets / "textures" / "noise-tile.png", std::ios::binary);
    const std::string bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    CHECK(bytes.size() > 100);
    try {
        const auto d = gfx::detail::decodeImage(bytes, 1000, 100000000);
        std::printf("  noise-tile.png: %u x %u\n", d.width, d.height);
        CHECK(d.width > 0 && d.height > 0 && d.pixels.size() >= static_cast<size_t>(d.stride) * d.height);
    } catch (const std::exception& e) {
        std::printf("  threw: %s\n", e.what());
        CHECK(false);
    }
}

}  // namespace

int main(int argc, char** argv) {
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    if (argc != 3) {
        std::printf("usage: gfx_test <assets dir> <out dir>\n");
        return 2;
    }
    const fs::path assets = argv[1];
    g_dir = argv[2];
    fs::create_directories(g_dir);
    gfx::Device::get().init();
    gfx::Fonts::init();
    gfx::Theme::get().load(false);
    testText();
    testCanvas();
    testIcons(assets);
    testImages(assets);
    gfx::Device::get().shutdown();
    std::printf(g_failures ? "\n%d FAILED\n" : "\ngfx: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}
