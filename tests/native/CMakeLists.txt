cmake_minimum_required(VERSION 3.16)
project(tailscale_harmony_native_tests LANGUAGES C CXX)

enable_testing()
find_package(Threads REQUIRED)

get_filename_component(TS_HARMONY_REPOSITORY_ROOT
    "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)

add_library(tailscale_harmony_native_test_support STATIC
    "${TS_HARMONY_REPOSITORY_ROOT}/entry/src/main/cpp/tun_worker.cpp"
    "${TS_HARMONY_REPOSITORY_ROOT}/entry/src/main/cpp/engine_abi.cpp"
    "${TS_HARMONY_REPOSITORY_ROOT}/entry/src/main/cpp/go_probe_bridge.cpp"
    "${TS_HARMONY_REPOSITORY_ROOT}/entry/src/main/cpp/data_path_manager.cpp"
    "${TS_HARMONY_REPOSITORY_ROOT}/entry/src/main/cpp/tailscale_engine_bridge_core.cpp"
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/stub/tailscale_harmony_stub.cpp"
)
target_include_directories(tailscale_harmony_native_test_support PUBLIC
    "${TS_HARMONY_REPOSITORY_ROOT}/entry/src/main/cpp"
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/abi"
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/go/probe"
)
target_compile_features(tailscale_harmony_native_test_support PUBLIC cxx_std_17)
target_compile_definitions(tailscale_harmony_native_test_support PUBLIC
    TS_HARMONY_ENGINE_MODE_STUB=1)
target_link_libraries(tailscale_harmony_native_test_support PUBLIC Threads::Threads)

add_executable(native_foundation_tests native_foundation_test.cpp)
target_link_libraries(native_foundation_tests PRIVATE tailscale_harmony_native_test_support)

add_executable(engine_bridge_core_tests engine_bridge_core_test.cpp)
target_link_libraries(engine_bridge_core_tests PRIVATE tailscale_harmony_native_test_support)

# Compile the public ABI from a C translation unit to prevent accidental C++
# types or syntax from entering the stable boundary.
add_library(abi_c_header_smoke OBJECT abi_c_header_smoke.c)
target_include_directories(abi_c_header_smoke PRIVATE
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/abi"
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/go/probe"
)

if(MSVC)
    target_compile_options(tailscale_harmony_native_test_support PRIVATE /W4 /WX)
    target_compile_options(native_foundation_tests PRIVATE /W4 /WX)
    target_compile_options(engine_bridge_core_tests PRIVATE /W4 /WX)
    target_compile_options(abi_c_header_smoke PRIVATE /W4 /WX)
else()
    target_compile_options(tailscale_harmony_native_test_support PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
    target_compile_options(native_foundation_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
    target_compile_options(engine_bridge_core_tests PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
    target_compile_options(abi_c_header_smoke PRIVATE
        -Wall -Wextra -Wpedantic -Werror)
endif()

add_test(NAME native_foundation_tests COMMAND native_foundation_tests)
add_test(NAME engine_bridge_core_tests COMMAND engine_bridge_core_tests)
