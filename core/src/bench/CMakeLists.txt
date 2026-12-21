if(CV_BUILD_BENCHMARKS)
    add_executable(cv_bench main.cpp)
    target_link_libraries(cv_bench PRIVATE cv_workspace cv_options)
endif()
