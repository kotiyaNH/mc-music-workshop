cmake_minimum_required(VERSION 3.22)
project(midisynth)

add_library(midisynth SHARED native_synth.cpp)

# Android 15+ 16KB 页对齐
target_link_options(midisynth PRIVATE "-Wl,-z,max-page-size=16384")
target_link_libraries(midisynth log m)
