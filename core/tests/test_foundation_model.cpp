#include "chronovault/model_json.h"
#include "test_harness.h"

#include <fstream>
#include <sstream>

using namespace chronovault;

static std::string read_file(const std::string& p) {
    std::ifstream in(p);
    std::stringstream ss;
    ss << in.rdbuf();
    return ss.str();
}

CV_TEST(fixture_operations_roundtrip) {
    auto j = parse_json(read_file(std::string(CV_CONTRACTS_DIR) + "/fixtures/operations.json"));
    CV_REQUIRE(j.ok() && j->is_array());
    for (const auto& item : *j) {
        auto op = operation_from_json(item);
        CV_REQUIRE(op.ok());
        auto again = operation_from_json(to_json(*op));
        CV_REQUIRE(again.ok());
        CV_CHECK(*op == *again);
    }
    auto second = operation_from_json((*j)[1]);
    CV_CHECK(second->kind == OperationKind::rename);
    CV_CHECK_EQ(*second->new_path, std::string("notes/done.md"));
    CV_CHECK_EQ(second->lamport, std::uint64_t{2});
}

CV_TEST(operation_rejects_bad_input) {
    auto j = *parse_json(read_file(std::string(CV_CONTRACTS_DIR) + "/fixtures/operations.json"));
    auto bad = j[0];
    bad["path"] = "../etc/passwd";
    CV_CHECK(operation_from_json(bad).code() == ErrorCode::path_outside_workspace);
    bad = j[0];
    bad["id"] = "not-a-uuid";
    CV_CHECK(operation_from_json(bad).code() == ErrorCode::serialization_error);
    bad = j[0];
    bad["after_hash"] = "sha256:xyz";
    CV_CHECK(!operation_from_json(bad).ok());
    bad = j[0];
    bad["lamport"] = 0;
    CV_CHECK(!operation_from_json(bad).ok());
    CV_CHECK(!parse_json("{nope").ok());
}

CV_TEST(operation_request_validation) {
    auto r = operation_request_from_json(*parse_json(R"({"kind":"create","path":"a.txt","content_base64":"aGk="})"));
    CV_REQUIRE(r.ok());
    CV_CHECK(r->kind == OperationKind::create);
    CV_CHECK(operation_request_from_json(*parse_json(R"({"kind":"rename","path":"a"})")).code() ==
             ErrorCode::invalid_argument);
    CV_CHECK(operation_request_from_json(*parse_json(R"({"kind":"delete","path":"a"})")).ok());
    CV_CHECK(!operation_request_from_json(*parse_json(R"({"kind":"explode","path":"a"})")).ok());
}

CV_TEST(version_and_branch_roundtrip) {
    Version v{"7c1e9a2b-3d4f-4e5a-9b6c-7d8e9f0a1b2c", {"8d2f0b3c-4e5a-4f6b-8c7d-8e9f0a1b2c3d"},
              "5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d", std::nullopt, std::nullopt, "init", 3, now_rfc3339(), std::nullopt, std::nullopt};
    auto v2 = version_from_json(to_json(v));
    CV_REQUIRE(v2.ok());
    CV_CHECK(*v2 == v);
    Branch b{"5d2b8f0a-1c3e-4f6a-8b9d-0e1f2a3b4c5d", "main", v.id, std::nullopt, BranchOrigin::main, v.created_at};
    auto b2 = branch_from_json(to_json(b));
    CV_REQUIRE(b2.ok());
    CV_CHECK(*b2 == b);
}

CV_TEST(base64_and_time) {
    for (std::string s : {"", "f", "fo", "foo", "foob", "fooba", "foobar"}) {
        auto d = base64_decode(base64_encode(s));
        CV_REQUIRE(d.ok());
        CV_CHECK_EQ(*d, s);
    }
    CV_CHECK_EQ(base64_encode("foobar"), std::string("Zm9vYmFy"));
    CV_CHECK(!base64_decode("abc").ok());
    CV_CHECK(!base64_decode("a=bc").ok());
    auto t = now_rfc3339();
    CV_CHECK_EQ(t.size(), std::size_t{24});
    CV_CHECK_EQ(t.back(), 'Z');
}

CV_TEST(error_json_shape) {
    auto j = error_json(Error{ErrorCode::stack_underflow, "nothing to undo"});
    CV_CHECK_EQ(j["error"]["code"].get<std::string>(), std::string("stack_underflow"));
}

CV_TEST_MAIN()
