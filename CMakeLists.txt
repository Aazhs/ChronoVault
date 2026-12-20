cmake_minimum_required(VERSION 3.24)
project(chronovault_core VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

add_library(chronovault_core STATIC
    core/src/chronovault.cpp
)
target_include_directories(chronovault_core PUBLIC core/include)

enable_testing()
