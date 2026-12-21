cmake_minimum_required(VERSION 3.24)
project(chronovault_core VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
# Everything is hidden unless marked CV_API, so libchronovault exports exactly
# the C ABI (no C++ symbols leak into the FFI surface).
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

option(CV_BUILD_TESTS "Build ChronoVault core tests" ON)
option(CV_BUILD_BENCHMARKS "Build ChronoVault benchmarks" ON)
option(CV_WARNINGS_AS_ERRORS "Treat warnings as errors" OFF)
option(CV_BUILD_CLI "Build the cv command-line tool" ON)
option(CV_SANITIZE "Build with AddressSanitizer + UndefinedBehaviorSanitizer (GCC/Clang)" OFF)

# The shared library, its tests and the CLI land next to each other so the
# loader finds chronovault.dll / libchronovault.so without extra setup.
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)

enable_testing()

# Shared compile settings for every core module.
add_library(cv_options INTERFACE)
if(MSVC)
    target_compile_options(cv_options INTERFACE /W4 /permissive-)
    # C4996 flags portable C functions (fopen, sscanf) as "unsafe" in favour of
    # Microsoft-only *_s variants; keep the portable code and silence it.
    target_compile_definitions(cv_options INTERFACE _CRT_SECURE_NO_WARNINGS)
    if(CV_WARNINGS_AS_ERRORS)
        target_compile_options(cv_options INTERFACE /WX)
    endif()
else()
    target_compile_options(cv_options INTERFACE -Wall -Wextra -Wpedantic)
    if(CV_WARNINGS_AS_ERRORS)
        target_compile_options(cv_options INTERFACE -Werror)
    endif()
endif()
if(CV_SANITIZE AND NOT MSVC)
    add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer -fno-sanitize-recover=undefined)
    add_link_options(-fsanitize=address,undefined)
endif()

# Vendored header-only JSON (nlohmann/json 3.11.3, MIT).
add_library(cv_json INTERFACE)
target_include_directories(cv_json SYSTEM INTERFACE core/third_party)

# Test harness include path.
add_library(cv_test_harness INTERFACE)
target_include_directories(cv_test_harness INTERFACE core/tests)

# Registers a test executable: cv_add_test(name SOURCES ... LIBS ...)
function(cv_add_test name)
    if(NOT CV_BUILD_TESTS)
        return()
    endif()
    cmake_parse_arguments(T "" "" "SOURCES;LIBS" ${ARGN})
    add_executable(${name} ${T_SOURCES})
    target_link_libraries(${name} PRIVATE ${T_LIBS} cv_test_harness cv_options)
    add_test(NAME ${name} COMMAND ${name})
endfunction()

# ---- Modules -------------------------------------------------------------
# Each module owns core/src/<module>/CMakeLists.txt and defines target cv_<module>.
# Dependency order: foundation -> ops, graph, snapshot -> sync -> workspace -> capi.
add_subdirectory(core/src/foundation)
foreach(module ops graph snapshot sync workspace capi bench)
    if(EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/core/src/${module}/CMakeLists.txt)
        add_subdirectory(core/src/${module})
    endif()
endforeach()

# Backwards-compatible aggregate target.
add_library(chronovault_core INTERFACE)
target_link_libraries(chronovault_core INTERFACE cv_foundation)
foreach(module ops graph snapshot sync workspace)
    if(TARGET cv_${module})
        target_link_libraries(chronovault_core INTERFACE cv_${module})
    endif()
endforeach()

# ---- Tools ---------------------------------------------------------------
if(CV_BUILD_CLI)
    add_subdirectory(core/tools/cv)
endif()
