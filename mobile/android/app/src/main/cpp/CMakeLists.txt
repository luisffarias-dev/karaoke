cmake_minimum_required(VERSION 3.22.1)

project(karaoke_audio_engine)

find_package(oboe REQUIRED CONFIG)

set(MOBILE_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../..")

include("${MOBILE_ROOT}/rnnoise.cmake")

add_library(karaoke_audio_engine SHARED
    audio_engine.cpp
)

target_compile_features(karaoke_audio_engine PRIVATE
    cxx_std_17
)

target_include_directories(karaoke_audio_engine PRIVATE
    "${MOBILE_ROOT}"
)

target_link_libraries(karaoke_audio_engine PRIVATE
    oboe::oboe
    karaogo_rnnoise
    log
)
