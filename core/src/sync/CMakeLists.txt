add_library(cv_sync STATIC
    clock.cpp
    file_io.cpp
    lamport.cpp
    queue.cpp
    queue_json.cpp
    durable_queue.cpp
    retry.cpp
    transport.cpp
    engine.cpp
)
target_include_directories(cv_sync PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(cv_sync PUBLIC cv_foundation PRIVATE cv_options)

cv_add_test(test_sync_core
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/sync/test_sync_core.cpp
    LIBS cv_sync)

cv_add_test(test_sync_engine
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/sync/test_sync_engine.cpp
    LIBS cv_sync)
