# C ABI (CV-06): the shared library Flutter loads through Dart FFI and the
# `cv` CLI links against. Only CV_API symbols are exported.
add_library(chronovault SHARED
    chronovault_c.cpp
)
target_include_directories(chronovault PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(chronovault PRIVATE cv_workspace cv_options)
target_compile_definitions(chronovault PRIVATE CV_BUILDING_SHARED INTERFACE CV_USING_SHARED)
# Export exactly the C ABI. Hidden visibility handles our code; the export list
# also drops weak standard-library template instances that libstdc++/libc++
# mark visible. Windows exports only dllexport (CV_API) symbols already.
if(APPLE)
    target_link_options(chronovault PRIVATE "LINKER:-exported_symbol,_cv_*")
elseif(UNIX)
    target_link_options(chronovault PRIVATE "LINKER:--version-script=${CMAKE_CURRENT_SOURCE_DIR}/chronovault.map")
    set_property(TARGET chronovault APPEND PROPERTY LINK_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/chronovault.map)
endif()

set_target_properties(chronovault PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN ON)

option(CV_BUNDLE_LIBRARY "Build a single unversioned Flutter code asset" OFF)
if(CV_BUNDLE_LIBRARY)
    # Avoid symlinks, versioned install names and generator-specific subfolders.
    set_target_properties(chronovault PROPERTIES
        RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_BINARY_DIR}/bin"
        LIBRARY_OUTPUT_DIRECTORY_RELEASE "${CMAKE_BINARY_DIR}/bin")
else()
    set_target_properties(chronovault PROPERTIES VERSION ${PROJECT_VERSION} SOVERSION 1)
endif()

cv_add_test(test_capi
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/capi/test_capi.cpp
    LIBS chronovault cv_json)
