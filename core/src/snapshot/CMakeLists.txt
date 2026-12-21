add_library(cv_snapshot STATIC
    fs_util.cpp
    local_fs.cpp
    cipher.cpp
    file_content_store.cpp
    chunker.cpp
    manifest.cpp
    snapshot_ops.cpp
)
target_include_directories(cv_snapshot PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(cv_snapshot PUBLIC cv_foundation PRIVATE cv_options)

set(CV_SNAPSHOT_TESTS ${PROJECT_SOURCE_DIR}/core/tests/snapshot)
cv_add_test(test_snapshot_fs
    SOURCES ${CV_SNAPSHOT_TESTS}/test_snapshot_fs.cpp
    LIBS cv_snapshot)
cv_add_test(test_snapshot_store
    SOURCES ${CV_SNAPSHOT_TESTS}/test_snapshot_store.cpp
    LIBS cv_snapshot)
cv_add_test(test_snapshot_chunker
    SOURCES ${CV_SNAPSHOT_TESTS}/test_snapshot_chunker.cpp
    LIBS cv_snapshot)
cv_add_test(test_snapshot_manifest
    SOURCES ${CV_SNAPSHOT_TESTS}/test_snapshot_manifest.cpp
    LIBS cv_snapshot)
