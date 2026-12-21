# Pinned portable C implementation. Keep crypto symbols private to the core.
set(CV_MONOCYPHER_DIR ${PROJECT_SOURCE_DIR}/core/third_party/monocypher)
add_library(cv_monocypher STATIC
    ${CV_MONOCYPHER_DIR}/monocypher.c
    ${CV_MONOCYPHER_DIR}/monocypher-ed25519.c)
target_include_directories(cv_monocypher PUBLIC ${CV_MONOCYPHER_DIR})
set_target_properties(cv_monocypher PROPERTIES C_STANDARD 11 C_VISIBILITY_PRESET hidden)

add_library(cv_snapshot STATIC
    fs_util.cpp
    local_fs.cpp
    cipher.cpp
    aead_cipher.cpp
    file_content_store.cpp
    chunker.cpp
    manifest.cpp
    snapshot_ops.cpp
)
target_include_directories(cv_snapshot PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(cv_snapshot PUBLIC cv_foundation PRIVATE cv_options cv_monocypher)
if(WIN32)
    target_link_libraries(cv_snapshot PRIVATE bcrypt)
elseif(APPLE)
    find_library(CV_SECURITY_FRAMEWORK Security REQUIRED)
    target_link_libraries(cv_snapshot PRIVATE ${CV_SECURITY_FRAMEWORK})
endif()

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
