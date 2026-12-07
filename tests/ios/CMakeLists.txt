# iPadOS test apps (docs/ipad/PLAN.md P3). Each is an executable that tools/ios/run-app.sh wraps into an app bundle
# (packaging/ios/make-ipa.sh) and runs in the simulator. Added by tests/CMakeLists.txt when ST_IOS.
add_executable(runloop_app runloop_app/main.mm)
target_link_libraries(runloop_app PRIVATE st_core "-framework UIKit" "-framework Foundation")
add_subdirectory(gfx)
add_subdirectory(ui_gallery)
add_subdirectory(audio_out)
add_subdirectory(login_app)
