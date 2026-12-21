add_library(cv_foundation STATIC
    error.cpp
    log.cpp
    uuid.cpp
    sha256.cpp
    path_guard.cpp
    storage.cpp
    model.cpp
    integrity.cpp
)
target_include_directories(cv_foundation PUBLIC ${PROJECT_SOURCE_DIR}/core/include)
target_link_libraries(cv_foundation PUBLIC cv_json PRIVATE cv_options)

cv_add_test(test_foundation
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/test_foundation.cpp
    LIBS cv_foundation)

cv_add_test(test_foundation_storage
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/test_foundation_storage.cpp
    LIBS cv_foundation)

cv_add_test(test_foundation_model
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/test_foundation_model.cpp
    LIBS cv_foundation)
if(CV_BUILD_TESTS)
    target_compile_definitions(test_foundation_model PRIVATE
        CV_CONTRACTS_DIR="${PROJECT_SOURCE_DIR}/contracts")
endif()

cv_add_test(test_foundation_integrity
    SOURCES ${PROJECT_SOURCE_DIR}/core/tests/test_foundation_integrity.cpp
    LIBS cv_foundation)
