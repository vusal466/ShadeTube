// Draws an SVG with lunasvg inside the simulator, as gfx/Icons_lunasvg.cpp will (docs/ipad/PLAN.md P1.1).
//
//   svg_check <out.png>
#include <lunasvg.h>

#include <cstdio>

int main(int argc, char** argv) {
    if (argc != 2) return 1;
    auto document = lunasvg::Document::loadFromData(
        R"(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path fill="#deff47" d="M13 2 4 14h6l-1 8 9-12h-6z"/></svg>)");
    if (!document) return 2;
    lunasvg::Bitmap bitmap = document->renderToBitmap(96, 96);
    if (bitmap.isNull() || bitmap.width() != 96) return 3;
    const unsigned char* centre = bitmap.data() + 48 * bitmap.stride() + 48 * 4;
    if (centre[3] != 255) return 4;   // inside the bolt: opaque
    if (!bitmap.writeToPng(argv[1])) return 5;
    std::printf("svg: ok (lunasvg %s)\n", LUNASVG_VERSION_STRING);
    return 0;
}
