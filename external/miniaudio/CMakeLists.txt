# miniaudio 0.11.26 by David Reid, vendored from https://github.com/mackron/miniaudio (miniaudio.h and its
# two-line miniaudio.c, tag 0.11.26) with one fix: the mach_absolute_time timer (taken on iOS, where
# MAC_OS_X_VERSION_MIN_REQUIRED is not defined) divided integers, so the null device's clock ran in whole seconds. Public domain or MIT-0: see LICENSE. The audio output on Linux
# (src/audio/MiniaudioOutput): PulseAudio (PipeWire's pulse server too), ALSA, and the null backend for tests. The
# backends' libraries are loaded at run time (dlopen), so nothing links against libpulse / libasound.
add_library(miniaudio STATIC miniaudio.c miniaudio.h)
target_include_directories(miniaudio SYSTEM PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_compile_definitions(miniaudio PUBLIC
    MA_ENABLE_ONLY_SPECIFIC_BACKENDS MA_ENABLE_NULL
    $<IF:$<BOOL:${APPLE}>,MA_ENABLE_COREAUDIO,MA_ENABLE_PULSEAUDIO$<SEMICOLON>MA_ENABLE_ALSA>
    MA_NO_DECODING MA_NO_ENCODING MA_NO_GENERATION MA_NO_RESOURCE_MANAGER MA_NO_NODE_GRAPH MA_NO_ENGINE)
find_package(Threads REQUIRED)
target_link_libraries(miniaudio PUBLIC ${CMAKE_DL_LIBS} Threads::Threads m)
if(APPLE)
    # macOS: CoreAudio (miniaudio's runtime linking off, the frameworks linked directly).
    target_compile_definitions(miniaudio PUBLIC MA_NO_RUNTIME_LINKING)
    target_link_libraries(miniaudio PUBLIC "-framework CoreFoundation" "-framework CoreAudio" "-framework AudioToolbox")
endif()
if(CMAKE_SYSTEM_NAME STREQUAL "iOS")
    # iOS: miniaudio's Core Audio backend talks to AVAudioSession through Objective-C, so the one source file is compiled
    # as Objective-C (miniaudio's documentation, "macOS and iOS"), with ARC (its __bridge macros follow __has_feature).
    set_source_files_properties(miniaudio.c PROPERTIES COMPILE_OPTIONS "-x;objective-c;-fobjc-arc")
    target_link_libraries(miniaudio PUBLIC "-framework Foundation" "-framework AVFoundation")
endif()
set_target_properties(miniaudio PROPERTIES POSITION_INDEPENDENT_CODE ON)
