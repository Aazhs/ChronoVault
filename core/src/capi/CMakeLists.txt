# C ABI (CV-06): the shared library Flutter loads through Dart FFI and the
# `cv` CLI links against. Only CV_API symbols are exported.
add_library(chronovault SHARED
    chronovault_c.cpp
)
target_include_directories(chronovault PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(chronovault PRIVATE cv_workspace cv_options)
target_compile_definitions(chronovault PRIVATE CV_BUILDING_SHARED INTERFACE CV_USING_SHARED)
set_target_properties(chronovault PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN ON
    VERSION ${PROJECT_VERSION}
    SOVERSION 1)

cv_add_test(test_capi
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/capi/test_capi.cpp
    LIBS chronovault cv_json)
