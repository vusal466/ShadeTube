# audio_out (docs/ipad/PLAN.md P7): the engine's output device in the simulator, with the null backend or Core Audio.
add_executable(audio_out main.cpp)
target_link_libraries(audio_out PRIVATE st_audio st_core)
