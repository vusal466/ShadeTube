# login_app (docs/ipad/PLAN.md P8): the sign-in sheet (app/LoginWindow_ios.mm) against a fake local page, as a UIKit app
# that tools/ios/run-app.sh runs in the simulator.
add_executable(login_app main.mm ${CMAKE_SOURCE_DIR}/src/app/LoginWindow_ios.mm)
target_include_directories(login_app PRIVATE ${CMAKE_SOURCE_DIR}/src)
target_compile_options(login_app PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
target_link_libraries(login_app PRIVATE st_core "-framework UIKit" "-framework WebKit" "-framework Foundation" "-framework CoreGraphics")
target_compile_definitions(login_app PRIVATE ST_LOGIN_TRACE)
