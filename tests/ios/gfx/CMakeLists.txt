# gfx_test (docs/ipad/PLAN.md P4): text, canvas, icons (lunasvg) and image decoding inside the iPad simulator, no window.
# The assets are embedded like in the app (cmake/Assets.cmake, Mach-O form).
set(_assets ${CMAKE_SOURCE_DIR}/assets)
file(GLOB_RECURSE _icon_files RELATIVE ${_assets} CONFIGURE_DEPENDS ${_assets}/icons/*.svg)
set(_files fonts/BricolageGrotesque.ttf fonts/JetBrainsMono.ttf tokens/tokens.dark.json tokens/tokens.light.json
           textures/noise-tile.png logo/logo-mark.svg ${_icon_files})
add_executable(gfx_test gfx_test.cpp)
target_link_libraries(gfx_test PRIVATE st_gfx)
st_embed_assets(gfx_test FILES ${_files})
