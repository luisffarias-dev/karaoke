cmake_minimum_required(VERSION 3.22.1)
project(karaoke_audio_engine)

find_package(oboe REQUIRED CONFIG)

add_library(karaoke_audio_engine SHARED
    audio_engine.cpp
)

target_link_libraries(karaoke_audio_engine
    oboe::oboe
    log
)
