add_library(cv_graph STATIC
    version_tree.cpp
    diff.cpp
)
target_include_directories(cv_graph PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(cv_graph PUBLIC cv_foundation PRIVATE cv_options)

cv_add_test(test_graph_version_tree
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/graph/test_graph_version_tree.cpp
    LIBS cv_graph)

cv_add_test(test_graph_diff
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/graph/test_graph_diff.cpp
    LIBS cv_graph)

cv_add_test(test_graph_perf
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/graph/test_graph_perf.cpp
    LIBS cv_graph)
