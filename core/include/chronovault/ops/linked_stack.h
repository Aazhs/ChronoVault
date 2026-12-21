#pragma once
// Custom doubly-linked stack used for ChronoVault undo/redo history (CV-02).
//
// Deliberately NOT backed by std::stack / std::list / std::deque / std::vector:
// nodes are owned through a unique_ptr chain running top -> bottom (`below`),
// and each node keeps a non-owning back link (`above`). The back link is what
// lets a bounded stack discard its OLDEST entry (the bottom) in O(1).
//
// Complexity: push, pop, peek, size, empty, drop-oldest are all O(1);
// clear and destruction are O(n) and iterative (no recursion, so very deep
// stacks cannot overflow the call stack).
//
// Not thread-safe by itself; OperationEngine serializes access.

#include "chronovault/error.h"

#include <cstddef>
#include <iterator>
#include <memory>
#include <string>
#include <utility>

namespace chronovault {

template <typename T>
class LinkedStack {
    struct Node {
        explicit Node(T v) : value(std::move(v)) {}
        T value;
        std::unique_ptr<Node> below;  // owning link toward the bottom (older)
        Node* above = nullptr;        // non-owning link toward the top (newer)
    };

public:
    /// Forward iterator walking from the top of the stack to the bottom.
    class const_iterator {
    public:
        using iterator_category = std::forward_iterator_tag;
        using value_type = T;
        using difference_type = std::ptrdiff_t;
        using pointer = const T*;
        using reference = const T&;

        const_iterator() = default;
        reference operator*() const { return node_->value; }
        pointer operator->() const { return &node_->value; }
        const_iterator& operator++() {
            node_ = node_->below.get();
            return *this;
        }
        const_iterator operator++(int) {
            auto copy = *this;
            ++*this;
            return copy;
        }
        friend bool operator==(const const_iterator& a, const const_iterator& b) { return a.node_ == b.node_; }

    private:
        friend class LinkedStack;
        explicit const_iterator(const Node* n) : node_(n) {}
        const Node* node_ = nullptr;
    };

    /// capacity == 0 means unbounded. Otherwise pushing beyond `capacity`
    /// silently drops the oldest (bottom) entry in O(1).
    explicit LinkedStack(std::size_t capacity = 0) : capacity_(capacity) {}
    ~LinkedStack() { clear(); }

    LinkedStack(const LinkedStack&) = delete;
    LinkedStack& operator=(const LinkedStack&) = delete;
    LinkedStack(LinkedStack&&) = delete;
    LinkedStack& operator=(LinkedStack&&) = delete;

    /// Pushes onto the top. Returns true if the oldest entry was dropped to
    /// respect the capacity limit.
    bool push(T value) {
        auto node = std::make_unique<Node>(std::move(value));
        if (top_) {
            top_->above = node.get();
        } else {
            bottom_ = node.get();
        }
        node->below = std::move(top_);
        top_ = std::move(node);
        ++size_;
        if (capacity_ != 0 && size_ > capacity_) {
            drop_oldest();
            return true;
        }
        return false;
    }

    /// Removes and returns the top entry; stack_underflow if empty.
    Result<T> pop() {
        if (!top_) return Result<T>(ErrorCode::stack_underflow, "stack is empty");
        std::unique_ptr<Node> node = std::move(top_);
        top_ = std::move(node->below);
        if (top_) {
            top_->above = nullptr;
        } else {
            bottom_ = nullptr;
        }
        --size_;
        return Result<T>(std::move(node->value));
    }

    /// Pointer to the top entry (valid until the next mutation); stack_underflow if empty.
    Result<const T*> peek() const {
        if (!top_) return Result<const T*>(ErrorCode::stack_underflow, "stack is empty");
        return Result<const T*>(&top_->value);
    }

    std::size_t size() const noexcept { return size_; }
    bool empty() const noexcept { return size_ == 0; }
    std::size_t capacity() const noexcept { return capacity_; }
    /// Total number of entries ever discarded because of the capacity limit.
    std::size_t dropped_count() const noexcept { return dropped_; }

    /// Changes the capacity (0 = unbounded); trims the oldest entries if needed.
    void set_capacity(std::size_t capacity) {
        capacity_ = capacity;
        while (capacity_ != 0 && size_ > capacity_) drop_oldest();
    }

    void clear() noexcept {
        // Iterative teardown: a recursive unique_ptr chain destructor would
        // overflow the stack for very deep stacks.
        while (top_) {
            std::unique_ptr<Node> node = std::move(top_);
            top_ = std::move(node->below);
        }
        bottom_ = nullptr;
        size_ = 0;
    }

    const_iterator begin() const noexcept { return const_iterator(top_.get()); }
    const_iterator end() const noexcept { return const_iterator(nullptr); }

private:
    void drop_oldest() {
        Node* oldest = bottom_;
        if (oldest->above) {
            bottom_ = oldest->above;
            bottom_->below.reset();  // destroys `oldest`
        } else {
            top_.reset();
            bottom_ = nullptr;
        }
        --size_;
        ++dropped_;
    }

    std::unique_ptr<Node> top_;
    Node* bottom_ = nullptr;
    std::size_t size_ = 0;
    std::size_t capacity_ = 0;
    std::size_t dropped_ = 0;
};

} // namespace chronovault
