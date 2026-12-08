add_library(st_ui STATIC
    Acrylic.cpp Acrylic.h
    Anim.cpp Anim.h
    Clipboard.h
    Controls.cpp Controls.h
    FileDialog.h
    NativeMenu.h
    HoldGesture.cpp HoldGesture.h
    Layout.cpp Layout.h
    PageMotion.cpp PageMotion.h
    Micro.cpp Micro.h MicroPaint.cpp
    Platform.h
    Popups.cpp Popups.h
    ScrollDemo.cpp
    ScrollPhysics.cpp ScrollPhysics.h
    TextBox.cpp TextBox.h
    TextEdit.cpp TextEdit.h
    Widget.cpp Widget.h
    Window.cpp Window.h
)
target_link_libraries(st_ui PUBLIC st_gfx)
if(WIN32)
    # Win32 + Direct2D window, the clipboard.
    target_sources(st_ui PRIVATE Clipboard_win.cpp Window_win.cpp)
elseif(ST_IOS)
    # iPadOS (docs/ipad/PLAN.md P5): the window is a UIKit view showing cairo frames (docs/ipad/P5-CONTRACT.md); no GTK.
    target_sources(st_ui PRIVATE
        Clipboard_uikit.mm
        Drop_uikit.mm
        FileDialog_uikit.mm
        Keyboard_uikit.mm
        NativeMenu_uikit.mm
        Platform_uikit.mm
        Touch_uikit.mm
        Window_uikit.mm WindowUikit.h)
    target_link_libraries(st_ui PUBLIC "-framework UIKit" "-framework QuartzCore" "-framework CoreGraphics"
                                       "-framework UniformTypeIdentifiers" "-framework Foundation")
else()
    # GTK 4: the window (GtkDrawingArea showing cairo frames), the clipboard, file dialogs, the desktop's settings.
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(ST_UI_GTK REQUIRED IMPORTED_TARGET gtk4)
    target_sources(st_ui PRIVATE Clipboard_gtk.cpp FileDialog_gtk.cpp NativeMenu_gtk.cpp Platform_gtk.cpp Window_gtk.cpp)
    target_link_libraries(st_ui PUBLIC PkgConfig::ST_UI_GTK)
    if(APPLE)
        target_sources(st_ui PRIVATE MacChrome.mm MacChrome.h)   # the traffic lights
        set_source_files_properties(MacChrome.mm PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
        target_link_libraries(st_ui PUBLIC "-framework AppKit")
    endif()
endif()
