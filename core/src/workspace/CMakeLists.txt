# Workspace (CV-06): wires ops + graph + snapshot + sync behind one facade.
add_library(cv_workspace STATIC
    workspace.cpp
)
target_include_directories(cv_workspace PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(cv_workspace PUBLIC cv_ops cv_graph cv_snapshot cv_sync PRIVATE cv_options)

cv_add_test(test_workspace
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/workspace/test_workspace.cpp
    LIBS cv_workspace)
