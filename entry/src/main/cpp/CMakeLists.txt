# ========================================================================================= #
#  Tailscale for HarmonyOS.         														#
#  Hongzhe Xie                      														#
#  University of California, Davis    												   		#
# ========================================================================================= #

cmake_minimum_required(VERSION 3.16)
project(tailscale_harmony LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

get_filename_component(TS_HARMONY_REPOSITORY_ROOT
    "${CMAKE_CURRENT_SOURCE_DIR}/../../../.." ABSOLUTE)

if(DEFINED ENV{TS_HARMONY_ENGINE_MODE} AND
    NOT "$ENV{TS_HARMONY_ENGINE_MODE}" STREQUAL "")
    set(TS_HARMONY_ENGINE_MODE "$ENV{TS_HARMONY_ENGINE_MODE}" CACHE STRING
        "Native engine mode: Stub, GoProbe, or Tailscale" FORCE)
elseif(NOT DEFINED TS_HARMONY_ENGINE_MODE)
    set(TS_HARMONY_ENGINE_MODE "Stub" CACHE STRING
        "Native engine mode: Stub, GoProbe, or Tailscale")
endif()

# Hvigor does not include environment variables in its native-configuration
# fingerprint. The repository build wrapper therefore records the requested
# mode and checksum-verified probe location in an ignored, generated CMake
# input. Registering that input here makes Ninja reconfigure an existing build
# tree whenever the wrapper changes modes.
set(TS_HARMONY_ENGINE_REQUEST_FILE
    "${TS_HARMONY_REPOSITORY_ROOT}/build/cmake/native-engine-request.cmake")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    "${TS_HARMONY_ENGINE_REQUEST_FILE}")
if(DEFINED ENV{TS_HARMONY_ENGINE_REQUEST_ACTIVE} AND
   "$ENV{TS_HARMONY_ENGINE_REQUEST_ACTIVE}" STREQUAL "1")
    if(NOT EXISTS "${TS_HARMONY_ENGINE_REQUEST_FILE}")
        message(FATAL_ERROR
            "build-harmony requested an engine selection, but its generated "
            "CMake request is missing")
    endif()
    include("${TS_HARMONY_ENGINE_REQUEST_FILE}")
elseif(DEFINED ENV{TS_HARMONY_ENGINE_REQUEST_ACTIVE} AND
       NOT "$ENV{TS_HARMONY_ENGINE_REQUEST_ACTIVE}" STREQUAL "")
    message(FATAL_ERROR
        "TS_HARMONY_ENGINE_REQUEST_ACTIVE must be exactly 1 when set")
endif()

set_property(CACHE TS_HARMONY_ENGINE_MODE PROPERTY STRINGS Stub GoProbe Tailscale)

if(NOT TS_HARMONY_ENGINE_MODE STREQUAL "Stub" AND
   NOT TS_HARMONY_ENGINE_MODE STREQUAL "GoProbe" AND
   NOT TS_HARMONY_ENGINE_MODE STREQUAL "Tailscale")
    message(FATAL_ERROR
        "TS_HARMONY_ENGINE_MODE must be exactly Stub, GoProbe, or Tailscale; got "
        "'${TS_HARMONY_ENGINE_MODE}'")
endif()

set(TS_HARMONY_NATIVE_SOURCES
    napi_init.cpp
    tun_worker.cpp
    engine_abi.cpp
    go_probe_bridge.cpp
    data_path_manager.cpp
    tailscale_engine_bridge_core.cpp
    tailscale_engine_bridge.cpp
)

if(TS_HARMONY_ENGINE_MODE STREQUAL "Stub")
    list(APPEND TS_HARMONY_NATIVE_SOURCES
        "${TS_HARMONY_REPOSITORY_ROOT}/engine/stub/tailscale_harmony_stub.cpp")
elseif(TS_HARMONY_ENGINE_MODE STREQUAL "GoProbe")
    if(DEFINED ENV{TS_HARMONY_GO_PROBE_LIBRARY} AND
       NOT "$ENV{TS_HARMONY_GO_PROBE_LIBRARY}" STREQUAL "")
        set(TS_HARMONY_GO_PROBE_LIBRARY
            "$ENV{TS_HARMONY_GO_PROBE_LIBRARY}" CACHE FILEPATH
            "Checksum-verified OHOS GoProbe shared library" FORCE)
    endif()
    if(DEFINED ENV{TS_HARMONY_GO_PROBE_LIBRARY_SHA256} AND
       NOT "$ENV{TS_HARMONY_GO_PROBE_LIBRARY_SHA256}" STREQUAL "")
        set(TS_HARMONY_GO_PROBE_LIBRARY_SHA256
            "$ENV{TS_HARMONY_GO_PROBE_LIBRARY_SHA256}" CACHE STRING
            "Expected SHA-256 of the OHOS GoProbe shared library" FORCE)
    endif()
    if(NOT DEFINED TS_HARMONY_GO_PROBE_LIBRARY OR
       TS_HARMONY_GO_PROBE_LIBRARY STREQUAL "")
        message(FATAL_ERROR
            "GoProbe mode requires -DTS_HARMONY_GO_PROBE_LIBRARY=/absolute/path/"
            "to/libts_go_probe.so; Stub fallback is forbidden")
    endif()
    if(NOT IS_ABSOLUTE "${TS_HARMONY_GO_PROBE_LIBRARY}")
        message(FATAL_ERROR "TS_HARMONY_GO_PROBE_LIBRARY must be an absolute path")
    endif()
    if(NOT EXISTS "${TS_HARMONY_GO_PROBE_LIBRARY}")
        message(FATAL_ERROR
            "Verified GoProbe shared library is missing: "
            "${TS_HARMONY_GO_PROBE_LIBRARY}")
    endif()
    get_filename_component(TS_HARMONY_GO_PROBE_LIBRARY_NAME
        "${TS_HARMONY_GO_PROBE_LIBRARY}" NAME)
    if(NOT TS_HARMONY_GO_PROBE_LIBRARY_NAME STREQUAL "libts_go_probe.so")
        message(FATAL_ERROR
            "GoProbe artifact must be named libts_go_probe.so; got "
            "${TS_HARMONY_GO_PROBE_LIBRARY_NAME}")
    endif()
    if(NOT DEFINED TS_HARMONY_GO_PROBE_LIBRARY_SHA256 OR
       TS_HARMONY_GO_PROBE_LIBRARY_SHA256 STREQUAL "")
        message(FATAL_ERROR
            "GoProbe mode requires -DTS_HARMONY_GO_PROBE_LIBRARY_SHA256=<sha256>")
    endif()

    string(TOLOWER "${TS_HARMONY_GO_PROBE_LIBRARY_SHA256}"
        TS_HARMONY_EXPECTED_GO_PROBE_SHA256)
    file(SHA256 "${TS_HARMONY_GO_PROBE_LIBRARY}"
        TS_HARMONY_ACTUAL_GO_PROBE_SHA256)
    if(NOT TS_HARMONY_ACTUAL_GO_PROBE_SHA256 STREQUAL
       TS_HARMONY_EXPECTED_GO_PROBE_SHA256)
        message(FATAL_ERROR
            "GoProbe SHA-256 mismatch: expected "
            "${TS_HARMONY_EXPECTED_GO_PROBE_SHA256}, got "
            "${TS_HARMONY_ACTUAL_GO_PROBE_SHA256}")
    endif()
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
        "${TS_HARMONY_GO_PROBE_LIBRARY}")

    add_library(ts_harmony_go_probe SHARED IMPORTED GLOBAL)
    set_target_properties(ts_harmony_go_probe PROPERTIES
        IMPORTED_LOCATION "${TS_HARMONY_GO_PROBE_LIBRARY}"
        IMPORTED_NO_SONAME TRUE)
else()
    if(DEFINED ENV{TS_HARMONY_TAILSCALE_LIBRARY} AND
       NOT "$ENV{TS_HARMONY_TAILSCALE_LIBRARY}" STREQUAL "")
        set(TS_HARMONY_TAILSCALE_LIBRARY
            "$ENV{TS_HARMONY_TAILSCALE_LIBRARY}" CACHE FILEPATH
            "Checksum-verified OHOS Tailscale shared library" FORCE)
    endif()
    if(DEFINED ENV{TS_HARMONY_TAILSCALE_LIBRARY_SHA256} AND
       NOT "$ENV{TS_HARMONY_TAILSCALE_LIBRARY_SHA256}" STREQUAL "")
        set(TS_HARMONY_TAILSCALE_LIBRARY_SHA256
            "$ENV{TS_HARMONY_TAILSCALE_LIBRARY_SHA256}" CACHE STRING
            "Expected SHA-256 of the OHOS Tailscale shared library" FORCE)
    endif()
    if(NOT DEFINED TS_HARMONY_TAILSCALE_LIBRARY OR
       TS_HARMONY_TAILSCALE_LIBRARY STREQUAL "")
        message(FATAL_ERROR
            "Tailscale mode requires "
            "-DTS_HARMONY_TAILSCALE_LIBRARY=/absolute/path/to/libts_tailscale.so; "
            "GoProbe or Stub fallback is forbidden")
    endif()
    if(NOT IS_ABSOLUTE "${TS_HARMONY_TAILSCALE_LIBRARY}")
        message(FATAL_ERROR "TS_HARMONY_TAILSCALE_LIBRARY must be an absolute path")
    endif()
    if(NOT EXISTS "${TS_HARMONY_TAILSCALE_LIBRARY}")
        message(FATAL_ERROR
            "Verified Tailscale shared library is missing: "
            "${TS_HARMONY_TAILSCALE_LIBRARY}")
    endif()
    get_filename_component(TS_HARMONY_TAILSCALE_LIBRARY_NAME
        "${TS_HARMONY_TAILSCALE_LIBRARY}" NAME)
    if(NOT TS_HARMONY_TAILSCALE_LIBRARY_NAME STREQUAL "libts_tailscale.so")
        message(FATAL_ERROR
            "Tailscale artifact must be named libts_tailscale.so; got "
            "${TS_HARMONY_TAILSCALE_LIBRARY_NAME}")
    endif()
    if(NOT DEFINED TS_HARMONY_TAILSCALE_LIBRARY_SHA256 OR
       TS_HARMONY_TAILSCALE_LIBRARY_SHA256 STREQUAL "")
        message(FATAL_ERROR
            "Tailscale mode requires "
            "-DTS_HARMONY_TAILSCALE_LIBRARY_SHA256=<sha256>")
    endif()

    string(TOLOWER "${TS_HARMONY_TAILSCALE_LIBRARY_SHA256}"
        TS_HARMONY_EXPECTED_TAILSCALE_SHA256)
    file(SHA256 "${TS_HARMONY_TAILSCALE_LIBRARY}"
        TS_HARMONY_ACTUAL_TAILSCALE_SHA256)
    if(NOT TS_HARMONY_ACTUAL_TAILSCALE_SHA256 STREQUAL
       TS_HARMONY_EXPECTED_TAILSCALE_SHA256)
        message(FATAL_ERROR
            "Tailscale SHA-256 mismatch: expected "
            "${TS_HARMONY_EXPECTED_TAILSCALE_SHA256}, got "
            "${TS_HARMONY_ACTUAL_TAILSCALE_SHA256}")
    endif()
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
        "${TS_HARMONY_TAILSCALE_LIBRARY}")

    add_library(ts_harmony_tailscale SHARED IMPORTED GLOBAL)
    set_target_properties(ts_harmony_tailscale PROPERTIES
        IMPORTED_LOCATION "${TS_HARMONY_TAILSCALE_LIBRARY}"
        IMPORTED_NO_SONAME TRUE)
endif()

add_library(tailscale_harmony SHARED ${TS_HARMONY_NATIVE_SOURCES})
set_target_properties(tailscale_harmony PROPERTIES
    BUILD_RPATH ""
    INSTALL_RPATH ""
    SKIP_BUILD_RPATH TRUE
)

target_include_directories(tailscale_harmony PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/abi"
    "${TS_HARMONY_REPOSITORY_ROOT}/engine/go/probe"
)

target_compile_definitions(tailscale_harmony PRIVATE
    TS_HARMONY_BUILDING_LIBRARY=1
    TS_HARMONY_USE_HILOG=1
)

if(TS_HARMONY_ENGINE_MODE STREQUAL "GoProbe")
    target_compile_definitions(tailscale_harmony PRIVATE
        TS_HARMONY_ENGINE_MODE_GO_PROBE=1)
elseif(TS_HARMONY_ENGINE_MODE STREQUAL "Tailscale")
    target_compile_definitions(tailscale_harmony PRIVATE
        TS_HARMONY_ENGINE_MODE_TAILSCALE=1)
else()
    target_compile_definitions(tailscale_harmony PRIVATE
        TS_HARMONY_ENGINE_MODE_STUB=1)
endif()

target_compile_options(tailscale_harmony PRIVATE
    -Wall
    -Wextra
    -Wpedantic
    -fvisibility=hidden
    "-ffile-prefix-map=${TS_HARMONY_REPOSITORY_ROOT}=."
    "-fdebug-prefix-map=${TS_HARMONY_REPOSITORY_ROOT}=."
)

target_link_libraries(tailscale_harmony PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    pthread
)

if(TS_HARMONY_ENGINE_MODE STREQUAL "GoProbe")
    add_custom_target(ts_harmony_verify_go_probe
        COMMAND "${CMAKE_COMMAND}"
            "-DTS_VERIFY_ARTIFACT=${TS_HARMONY_GO_PROBE_LIBRARY}"
            "-DTS_VERIFY_SHA256=${TS_HARMONY_EXPECTED_GO_PROBE_SHA256}"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/verify_file_sha256.cmake"
        DEPENDS
            "${TS_HARMONY_GO_PROBE_LIBRARY}"
            "${CMAKE_CURRENT_SOURCE_DIR}/verify_file_sha256.cmake"
        COMMENT "Verifying the content-addressed OHOS Go runtime probe"
        VERBATIM)
    add_dependencies(tailscale_harmony ts_harmony_verify_go_probe)
    target_link_libraries(tailscale_harmony PRIVATE ts_harmony_go_probe)

    # Hvigor packages native libraries emitted beside the Node-API module.
    # This ALL target deliberately runs even when the bridge itself does not
    # relink, so repeated same-tree mode changes cannot retain or omit a stale
    # experimental runtime.
    add_custom_target(ts_harmony_stage_engine_artifact ALL
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${TS_HARMONY_GO_PROBE_LIBRARY}"
            "$<TARGET_FILE_DIR:tailscale_harmony>/libts_go_probe.so"
        COMMAND "${CMAKE_COMMAND}" -E rm -f
            "$<TARGET_FILE_DIR:tailscale_harmony>/libts_tailscale.so"
        DEPENDS tailscale_harmony ts_harmony_verify_go_probe
        COMMENT "Staging verified OHOS Go runtime probe for the HAP"
        VERBATIM)
elseif(TS_HARMONY_ENGINE_MODE STREQUAL "Tailscale")
    add_custom_target(ts_harmony_verify_tailscale
        COMMAND "${CMAKE_COMMAND}"
            "-DTS_VERIFY_ARTIFACT=${TS_HARMONY_TAILSCALE_LIBRARY}"
            "-DTS_VERIFY_SHA256=${TS_HARMONY_EXPECTED_TAILSCALE_SHA256}"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/verify_file_sha256.cmake"
        DEPENDS
            "${TS_HARMONY_TAILSCALE_LIBRARY}"
            "${CMAKE_CURRENT_SOURCE_DIR}/verify_file_sha256.cmake"
        COMMENT "Verifying the content-addressed OHOS Tailscale engine"
        VERBATIM)
    add_dependencies(tailscale_harmony ts_harmony_verify_tailscale)
    target_link_libraries(tailscale_harmony PRIVATE ts_harmony_tailscale)

    add_custom_target(ts_harmony_stage_engine_artifact ALL
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${TS_HARMONY_TAILSCALE_LIBRARY}"
            "$<TARGET_FILE_DIR:tailscale_harmony>/libts_tailscale.so"
        COMMAND "${CMAKE_COMMAND}" -E rm -f
            "$<TARGET_FILE_DIR:tailscale_harmony>/libts_go_probe.so"
        DEPENDS tailscale_harmony ts_harmony_verify_tailscale
        COMMENT "Staging verified OHOS Tailscale engine for the HAP"
        VERBATIM)
else()
    # Always remove the CMake-stage copy in Stub mode. The build wrapper also
    # clears downstream Hvigor copies and verifies the final HAP.
    add_custom_target(ts_harmony_stage_engine_artifact ALL
        COMMAND "${CMAKE_COMMAND}" -E rm -f
            "$<TARGET_FILE_DIR:tailscale_harmony>/libts_go_probe.so"
        COMMAND "${CMAKE_COMMAND}" -E rm -f
            "$<TARGET_FILE_DIR:tailscale_harmony>/libts_tailscale.so"
        DEPENDS tailscale_harmony
        COMMENT "Removing stale GoProbe artifact from the Stub native output"
        VERBATIM)
endif()
