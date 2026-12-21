#pragma once
// Tiny dependency-free test harness (CV-01).
//
//   #include "test_harness.h"
//   CV_TEST(stack_push_pop) { CV_CHECK(1 + 1 == 2); CV_CHECK_EQ(a, b); }
//   CV_TEST_MAIN()   // exactly once per test executable
//
// Each test file is its own executable registered with CTest.

#include <cstdio>
#include <functional>
#include <sstream>
#include <string>
#include <vector>

namespace cvtest {

struct Case {
    const char* name;
    std::function<void()> fn;
};

inline std::vector<Case>& registry() {
    static std::vector<Case> cases;
    return cases;
}
inline int& failures() {
    static int n = 0;
    return n;
}

struct Registrar {
    Registrar(const char* name, std::function<void()> fn) { registry().push_back({name, std::move(fn)}); }
};

inline void report(const char* file, int line, const std::string& what) {
    ++failures();
    std::fprintf(stderr, "  FAIL %s:%d: %s\n", file, line, what.c_str());
}

template <typename A, typename B>
std::string describe(const char* expr, const A& a, const B& b) {
    std::ostringstream os;
    if constexpr (requires { os << a; os << b; }) {
        os << expr << "  [" << a << " vs " << b << "]";
    } else {
        os << expr;
    }
    return os.str();
}

inline int run_all() {
    int failed_cases = 0;
    for (auto& c : registry()) {
        int before = failures();
        try {
            c.fn();
        } catch (const std::exception& e) {
            report(c.name, 0, std::string("uncaught exception: ") + e.what());
        } catch (...) {
            report(c.name, 0, "uncaught non-std exception");
        }
        bool ok = failures() == before;
        if (!ok) ++failed_cases;
        std::printf("[%s] %s\n", ok ? " OK " : "FAIL", c.name);
    }
    std::printf("%zu tests, %d failed\n", registry().size(), failed_cases);
    return failed_cases == 0 ? 0 : 1;
}

} // namespace cvtest

#define CV_TEST_CAT2(a, b) a##b
#define CV_TEST_CAT(a, b) CV_TEST_CAT2(a, b)
#define CV_TEST(name)                                                              \
    static void CV_TEST_CAT(cv_test_fn_, name)();                                  \
    static ::cvtest::Registrar CV_TEST_CAT(cv_test_reg_, name)(#name, &CV_TEST_CAT(cv_test_fn_, name)); \
    static void CV_TEST_CAT(cv_test_fn_, name)()

#define CV_CHECK(cond)                                                             \
    do {                                                                           \
        if (!(cond)) ::cvtest::report(__FILE__, __LINE__, #cond);                  \
    } while (0)

#define CV_CHECK_EQ(a, b)                                                          \
    do {                                                                           \
        /* copies: (a)/(b) may name members of temporaries */                  \
        const auto _cv_a = (a);                                                    \
        const auto _cv_b = (b);                                                    \
        if (!(_cv_a == _cv_b))                                                     \
            ::cvtest::report(__FILE__, __LINE__, ::cvtest::describe(#a " == " #b, _cv_a, _cv_b)); \
    } while (0)

// Fatal variant: returns from the test function on failure.
#define CV_REQUIRE(cond)                                                           \
    do {                                                                           \
        if (!(cond)) {                                                             \
            ::cvtest::report(__FILE__, __LINE__, "REQUIRE " #cond);                \
            return;                                                                \
        }                                                                          \
    } while (0)

#define CV_TEST_MAIN() \
    int main() { return ::cvtest::run_all(); }
