cmake_minimum_required(VERSION 3.16)
project(tailscale_harmony LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

get_filename_component(TS_HARMONY_REPOSITORY_ROOT
    "${CMAKE_CURRENT_SOURCE_DIR}/../../../.." ABSOLUTE)

add_library(tailscale_harmony SHARED
    napi_init.cpp
    tun_worker.cpp
    engine_abi.cpp
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/stub/tailscale_harmony_stub.cpp"
)

target_include_directories(tailscale_harmony PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/abi"
)

target_compile_definitions(tailscale_harmony PRIVATE
    TS_HARMONY_BUILDING_LIBRARY=1
    TS_HARMONY_USE_HILOG=1
)

target_compile_options(tailscale_harmony PRIVATE
    -Wall
    -Wextra
    -Wpedantic
    -fvisibility=hidden
)

target_link_libraries(tailscale_harmony PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    pthread
)
