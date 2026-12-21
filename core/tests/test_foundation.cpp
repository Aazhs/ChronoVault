#include "chronovault/error.h"
#include "chronovault/log.h"
#include "chronovault/uuid.h"
#include "chronovault/chronovault_c.h"
#include "test_harness.h"

#include <set>
#include <string>

using namespace chronovault;

CV_TEST(uuid_v4_is_canonical_and_unique) {
    std::set<std::string> seen;
    for (int i = 0; i < 1000; ++i) {
        auto id = new_id();
        CV_CHECK_EQ(id.size(), std::size_t{36});
        CV_CHECK_EQ(id[14], '4');
        CV_CHECK(id[19] == '8' || id[19] == '9' || id[19] == 'a' || id[19] == 'b');
        CV_CHECK(Uuid::is_valid(id));
        seen.insert(id);
    }
    CV_CHECK_EQ(seen.size(), std::size_t{1000});
}

CV_TEST(uuid_parse_roundtrip_and_rejects_garbage) {
    auto u = Uuid::parse("6F9619FF-8B86-D011-B42D-00CF4FC964FF");
    CV_REQUIRE(u.has_value());
    CV_CHECK_EQ(u->to_string(), std::string("6f9619ff-8b86-d011-b42d-00cf4fc964ff"));
    CV_CHECK(!Uuid::parse("6f9619ff8b86d011b42d00cf4fc964ff").has_value());
    CV_CHECK(!Uuid::parse("6f9619ff-8b86-d011-b42d-00cf4fc964fg").has_value());
    CV_CHECK(!Uuid::parse("").has_value());
    CV_CHECK(Uuid().is_nil());
    CV_CHECK(!Uuid::v4().is_nil());
}

// The numeric codes are part of the frozen C ABI: checked at compile time, for
// every code (a runtime comparison of two constants is MSVC warning C4127).
static_assert(static_cast<int>(ErrorCode::ok) == CV_OK);
static_assert(static_cast<int>(ErrorCode::invalid_argument) == CV_ERR_INVALID_ARGUMENT);
static_assert(static_cast<int>(ErrorCode::not_found) == CV_ERR_NOT_FOUND);
static_assert(static_cast<int>(ErrorCode::already_exists) == CV_ERR_ALREADY_EXISTS);
static_assert(static_cast<int>(ErrorCode::io_error) == CV_ERR_IO);
static_assert(static_cast<int>(ErrorCode::path_outside_workspace) == CV_ERR_PATH_OUTSIDE_WORKSPACE);
static_assert(static_cast<int>(ErrorCode::integrity_failure) == CV_ERR_INTEGRITY);
static_assert(static_cast<int>(ErrorCode::stack_underflow) == CV_ERR_STACK_UNDERFLOW);
static_assert(static_cast<int>(ErrorCode::invalid_state) == CV_ERR_INVALID_STATE);
static_assert(static_cast<int>(ErrorCode::cycle_detected) == CV_ERR_CYCLE_DETECTED);
static_assert(static_cast<int>(ErrorCode::conflict) == CV_ERR_CONFLICT);
static_assert(static_cast<int>(ErrorCode::cancelled) == CV_ERR_CANCELLED);
static_assert(static_cast<int>(ErrorCode::serialization_error) == CV_ERR_SERIALIZATION);
static_assert(static_cast<int>(ErrorCode::unsupported) == CV_ERR_UNSUPPORTED);
static_assert(static_cast<int>(ErrorCode::transport_error) == CV_ERR_TRANSPORT);
static_assert(static_cast<int>(ErrorCode::crypto_error) == CV_ERR_CRYPTO);
static_assert(static_cast<int>(ErrorCode::internal) == CV_ERR_INTERNAL);

CV_TEST(error_codes_match_c_abi) {
    CV_CHECK_EQ(to_string(ErrorCode::cycle_detected), std::string_view("cycle_detected"));
    CV_CHECK(error_code_from_string("conflict") == ErrorCode::conflict);
    CV_CHECK(error_code_from_string("nope") == ErrorCode::internal);
}

static Result<int> half(int v) {
    if (v % 2) return Result<int>(ErrorCode::invalid_argument, "odd");
    return v / 2;
}
static Result<int> quarter(int v) {
    auto h = half(v);
    CV_RETURN_IF_ERROR(h);
    return half(*h);
}
static Status check_even(int v) {
    CV_RETURN_IF_ERROR(half(v));
    return {};
}

CV_TEST(status_and_result_propagation) {
    CV_CHECK(quarter(8).ok());
    CV_CHECK_EQ(*quarter(8), 2);
    CV_CHECK(quarter(6).code() == ErrorCode::invalid_argument);
    CV_CHECK(check_even(4).ok());
    CV_CHECK_EQ(check_even(3).message(), std::string("odd"));
    Status ok;
    CV_CHECK(ok.ok());
    CV_CHECK(ok.message().empty());
}

CV_TEST(log_sink_respects_level) {
    int count = 0;
    log::set_sink([&](log::Level, std::string_view, std::string_view) { ++count; });
    log::set_min_level(log::Level::warn);
    log::info("test", "dropped");
    log::warn("test", "kept");
    log::error("test", "kept");
    CV_CHECK_EQ(count, 2);
    log::set_sink(nullptr);
    log::warn("test", "no sink");
    CV_CHECK_EQ(count, 2);
}

CV_TEST_MAIN()
