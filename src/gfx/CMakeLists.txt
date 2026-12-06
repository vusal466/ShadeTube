add_library(st_gfx STATIC
    Bitmap.h
    Canvas.h
    ComPtr.h
    Device.h
    IconGrid.h
    Icons.h
    ImageCache.cpp ImageCache.h
    ImageDecode.h
    Text.cpp Text.h
    TextShape.h
    Theme.cpp Theme.h
    ThemeSpec.cpp ThemeSpec.h
    Types.cpp Types.h
)
if(WIN32)
    # Direct2D / DirectWrite / WIC backends.
    target_sources(st_gfx PRIVATE
        Bitmap_win.cpp
        Canvas_d2d.cpp
        Device_win.cpp
        Icons_d2d.cpp
        ImageDecode_win.cpp
        Text_dwrite.cpp
        TextShape_d2d.cpp)
    # dcomp: DirectComposition, the swap chain of a window with a system backdrop (Mica, WindowTarget::useComposition).
    target_link_libraries(st_gfx PUBLIC st_core dcomp)
else()
    # cairo (drawing), Pango + HarfBuzz + fontconfig (text, the bundled fonts), librsvg (icons), libjpeg-turbo / libpng /
    # libwebp (artwork), GIO (the network monitor).
    # ST_LIBJPEG_STATIC: the install prefix of a static libjpeg-turbo to link in instead of the system's libjpeg, its
    # symbols kept private to the binary (the AppImage, tools/package-linux.sh build_libjpeg: a bundled libjpeg.so.8
    # would also be the one the system's GTK and libtiff get, issue #7).
    set(ST_LIBJPEG_STATIC "" CACHE PATH "static libjpeg-turbo prefix to link in (AppImage)")
    set(_st_jpeg_pc libjpeg)
    if(ST_LIBJPEG_STATIC)
        set(_st_jpeg_pc "")
    endif()
    set(_st_svg_pc librsvg-2.0)
    if(ST_IOS)
        set(_st_svg_pc "")
    endif()
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(ST_GFX_DEPS REQUIRED IMPORTED_TARGET
        cairo pangocairo pangoft2 fontconfig harfbuzz ${_st_svg_pc} libpng ${_st_jpeg_pc} libwebp gdk-pixbuf-2.0 gio-2.0)
    if(ST_LIBJPEG_STATIC)
        target_include_directories(st_gfx BEFORE PRIVATE "${ST_LIBJPEG_STATIC}/include")
        target_link_libraries(st_gfx PRIVATE "${ST_LIBJPEG_STATIC}/lib/libjpeg.a")
        target_link_options(st_gfx INTERFACE "LINKER:--exclude-libs,libjpeg.a")
    endif()
    if(ST_IOS)
        # iPadOS (docs/ipad/PLAN.md P4): librsvg (Rust, no iOS build here) is replaced by lunasvg + plutovg, found in the
        # cross-built dependency prefix (tools/ios/build-deps.sh). fonts.conf is located by FontConfig_ios.mm.
        find_library(ST_LUNASVG_LIB lunasvg REQUIRED PATHS ${CMAKE_FIND_ROOT_PATH} PATH_SUFFIXES lib NO_DEFAULT_PATH)
        find_library(ST_PLUTOVG_LIB plutovg REQUIRED PATHS ${CMAKE_FIND_ROOT_PATH} PATH_SUFFIXES lib NO_DEFAULT_PATH)
        find_path(ST_LUNASVG_INCLUDE lunasvg.h REQUIRED PATHS ${CMAKE_FIND_ROOT_PATH} PATH_SUFFIXES include include/lunasvg
                  NO_DEFAULT_PATH)
        target_sources(st_gfx PRIVATE
            Bitmap_cairo.cpp
            Blur.cpp Blur.h
            Canvas_cairo.cpp
            Device_linux.cpp
            FontConfig_ios.h FontConfig_ios.mm
            Icons_lunasvg.cpp
            ImageDecode_linux.cpp
            Text_pango.cpp)
        target_include_directories(st_gfx PRIVATE ${ST_LUNASVG_INCLUDE})
        target_link_libraries(st_gfx PUBLIC st_core PkgConfig::ST_GFX_DEPS ${ST_LUNASVG_LIB} ${ST_PLUTOVG_LIB} c++
                              "-framework Foundation")
    else()
        target_sources(st_gfx PRIVATE
            Bitmap_cairo.cpp
            Blur.cpp Blur.h
            Canvas_cairo.cpp
            Device_linux.cpp
            Icons_rsvg.cpp
            ImageDecode_linux.cpp
            Text_pango.cpp)
        target_link_libraries(st_gfx PUBLIC st_core PkgConfig::ST_GFX_DEPS)
    endif()
endif()
