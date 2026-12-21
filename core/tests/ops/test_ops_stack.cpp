#include "chronovault/ops/linked_stack.h"
#include "chronovault/ops/engine.h"
#include "test_harness.h"

#include <string>
#include <vector>

using namespace chronovault;

CV_TEST(stack_starts_empty) {
    LinkedStack<int> s;
    CV_CHECK(s.empty());
    CV_CHECK_EQ(s.size(), std::size_t{0});
    CV_CHECK(s.begin() == s.end());
}

CV_TEST(stack_push_pop_lifo) {
    LinkedStack<int> s;
    for (int i = 1; i <= 5; ++i) CV_CHECK(!s.push(i));
    CV_CHECK_EQ(s.size(), std::size_t{5});
    for (int i = 5; i >= 1; --i) {
        auto r = s.pop();
        CV_REQUIRE(r.ok());
        CV_CHECK_EQ(*r, i);
    }
    CV_CHECK(s.empty());
}

CV_TEST(stack_peek_does_not_remove) {
    LinkedStack<std::string> s;
    s.push("a");
    s.push("b");
    auto p = s.peek();
    CV_REQUIRE(p.ok());
    CV_CHECK_EQ(**p, std::string("b"));
    CV_CHECK_EQ(s.size(), std::size_t{2});
}

CV_TEST(stack_underflow_is_an_error_not_ub) {
    LinkedStack<int> s;
    auto p = s.pop();
    CV_CHECK(!p.ok());
    CV_CHECK(p.code() == ErrorCode::stack_underflow);
    auto k = s.peek();
    CV_CHECK(k.code() == ErrorCode::stack_underflow);
    s.push(1);
    CV_CHECK(s.pop().ok());
    CV_CHECK(s.pop().code() == ErrorCode::stack_underflow);
    CV_CHECK(s.peek().code() == ErrorCode::stack_underflow);
}

CV_TEST(stack_iterates_top_to_bottom) {
    LinkedStack<int> s;
    for (int i = 1; i <= 4; ++i) s.push(i);
    std::vector<int> seen;
    for (int v : s) seen.push_back(v);
    CV_CHECK((seen == std::vector<int>{4, 3, 2, 1}));
}

CV_TEST(stack_capacity_drops_oldest) {
    LinkedStack<int> s(3);
    CV_CHECK(!s.push(1));
    CV_CHECK(!s.push(2));
    CV_CHECK(!s.push(3));
    CV_CHECK(s.push(4));  // drops 1
    CV_CHECK(s.push(5));  // drops 2
    CV_CHECK_EQ(s.size(), std::size_t{3});
    CV_CHECK_EQ(s.dropped_count(), std::size_t{2});
    std::vector<int> seen(s.begin(), s.end());
    CV_CHECK((seen == std::vector<int>{5, 4, 3}));
    CV_CHECK_EQ(*s.pop(), 5);
    CV_CHECK_EQ(*s.pop(), 4);
    CV_CHECK_EQ(*s.pop(), 3);
    CV_CHECK(s.pop().code() == ErrorCode::stack_underflow);
}

CV_TEST(stack_capacity_one) {
    LinkedStack<int> s(1);
    s.push(1);
    CV_CHECK(s.push(2));
    CV_CHECK_EQ(s.size(), std::size_t{1});
    CV_CHECK_EQ(*s.pop(), 2);
    CV_CHECK(s.empty());
    s.push(9);
    CV_CHECK_EQ(**s.peek(), 9);
}

CV_TEST(stack_set_capacity_trims) {
    LinkedStack<int> s;
    for (int i = 0; i < 10; ++i) s.push(i);
    s.set_capacity(4);
    CV_CHECK_EQ(s.size(), std::size_t{4});
    std::vector<int> seen(s.begin(), s.end());
    CV_CHECK((seen == std::vector<int>{9, 8, 7, 6}));
}

CV_TEST(stack_clear_and_reuse) {
    LinkedStack<int> s;
    for (int i = 0; i < 100; ++i) s.push(i);
    s.clear();
    CV_CHECK(s.empty());
    CV_CHECK(s.begin() == s.end());
    s.push(7);
    CV_CHECK_EQ(*s.pop(), 7);
}

CV_TEST(stack_ten_thousand_push_pop) {
    LinkedStack<int> s;
    for (int i = 0; i < 10000; ++i) s.push(i);
    CV_CHECK_EQ(s.size(), std::size_t{10000});
    for (int i = 9999; i >= 0; --i) {
        auto r = s.pop();
        CV_REQUIRE(r.ok());
        CV_CHECK_EQ(*r, i);
    }
    CV_CHECK(s.empty());
}

CV_TEST(stack_deep_destruction_does_not_overflow) {
    LinkedStack<int> s;
    for (int i = 0; i < 1000000; ++i) s.push(i);
}

CV_TEST(stack_bounded_million_pushes_keeps_size) {
    LinkedStack<int> s(100);
    for (int i = 0; i < 100000; ++i) s.push(i);
    CV_CHECK_EQ(s.size(), std::size_t{100});
    CV_CHECK_EQ(**s.peek(), 99999);
}

CV_TEST(undo_redo_stacks_are_distinct_types) {
    UndoStack u(2);
    RedoStack r;
    StackEntry e;
    e.op.id = "x";
    u.push(e);
    r.push(e);
    CV_CHECK_EQ(u.capacity(), std::size_t{2});
    CV_CHECK_EQ(u.size(), std::size_t{1});
    CV_CHECK_EQ(r.size(), std::size_t{1});
}

CV_TEST_MAIN()
