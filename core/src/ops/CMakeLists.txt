add_library(cv_ops STATIC
    commands.cpp
    engine.cpp
)
target_include_directories(cv_ops PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(cv_ops PUBLIC cv_foundation PRIVATE cv_options)

cv_add_test(test_ops_stack
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/ops/test_ops_stack.cpp
    LIBS cv_ops)

cv_add_test(test_ops_commands
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/ops/test_ops_commands.cpp
    LIBS cv_ops)

cv_add_test(test_ops_engine
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/ops/test_ops_engine.cpp
    LIBS cv_ops)
