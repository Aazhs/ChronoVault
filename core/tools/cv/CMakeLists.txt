# cv CLI (CV-17). Links only the public C ABI (shared library), like Flutter.
add_executable(cv main.cpp)
target_link_libraries(cv PRIVATE chronovault cv_json cv_options)

if(CV_BUILD_TESTS)
    add_test(NAME cli_e2e
        COMMAND ${CMAKE_COMMAND}
            -DCV=$<TARGET_FILE:cv>
            -DWORK=${CMAKE_CURRENT_BINARY_DIR}/e2e
            -P ${CMAKE_CURRENT_SOURCE_DIR}/tests/cli_e2e.cmake)
endif()
