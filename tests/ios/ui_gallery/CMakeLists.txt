# ui_gallery (docs/ipad/PLAN.md P5; docs/ipad/P5-CONTRACT.md piece E): an iPad UIKit app whose window is a ui::Window with a
# gallery of widgets (buttons with a click counter, a 200-row scrolling list with a context menu, a search field, a slider,
# a toast and a dialog). Started with `--script <dir>` it drives itself through uikit::Access (touch, keyboard, trackpad
# scroll), checks the results, saves a PNG per step into <dir> and exits; tools/ios/run-app.sh wraps it into an app bundle
# and runs it in the simulator. Assets are embedded like in tests/ios/gfx (cmake/Assets.cmake, Mach-O form).
set(_assets ${CMAKE_SOURCE_DIR}/assets)
file(GLOB_RECURSE _icon_files RELATIVE ${_assets} CONFIGURE_DEPENDS ${_assets}/icons/*.svg)
set(_files fonts/BricolageGrotesque.ttf fonts/JetBrainsMono.ttf tokens/tokens.dark.json tokens/tokens.light.json
           textures/noise-tile.png logo/logo-mark.svg ${_icon_files})
add_executable(ui_gallery main.mm)
target_link_libraries(ui_gallery PRIVATE st_ui "-framework UIKit" "-framework Foundation" "-framework QuartzCore")
st_embed_assets(ui_gallery FILES ${_files})
