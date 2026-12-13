enable_language(C)

set(RNNOISE_DIR "${CMAKE_CURRENT_LIST_DIR}/third_party/rnnoise")

add_library(karaogo_rnnoise STATIC
    "${RNNOISE_DIR}/src/denoise.c"
    "${RNNOISE_DIR}/src/rnn.c"
    "${RNNOISE_DIR}/src/rnn_data.c"
    "${RNNOISE_DIR}/src/pitch.c"
    "${RNNOISE_DIR}/src/kiss_fft.c"
    "${RNNOISE_DIR}/src/celt_lpc.c"
)

target_include_directories(karaogo_rnnoise PUBLIC
    "${RNNOISE_DIR}/include"
    "${RNNOISE_DIR}/src"
)

set_target_properties(karaogo_rnnoise PROPERTIES
    POSITION_INDEPENDENT_CODE ON
    C_STANDARD 99
    C_STANDARD_REQUIRED ON
)

if(MSVC)
    target_compile_definitions(karaogo_rnnoise PRIVATE
        _CRT_SECURE_NO_WARNINGS
        _USE_MATH_DEFINES
    )
else()
    target_link_libraries(karaogo_rnnoise PUBLIC m)
endif()
