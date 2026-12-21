// CV-06b. Report timings without machine-dependent pass/fail thresholds.
#include "chronovault/ops/linked_stack.h"
#include "chronovault/uuid.h"
#include "chronovault/workspace/workspace.h"

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>

using namespace chronovault;
namespace fs = std::filesystem;

namespace {
struct Scratch {
    fs::path path = fs::temp_directory_path() / ("cv-bench-" + new_id());
    Scratch() {
        if (!fs::create_directory(path)) throw std::runtime_error("cannot create scratch directory");
    }
    ~Scratch() {
        std::error_code ec;
        fs::remove_all(path, ec);
    }
};

template <typename F>
void measure(const char* phase, std::size_t count, F run) {
    const auto start = std::chrono::steady_clock::now();
    run();
    const auto elapsed = std::chrono::steady_clock::now() - start;
    std::cout << phase << ',' << count << ',' << std::chrono::duration<double, std::milli>(elapsed).count() << '\n';
}

template <typename T>
T checked(Result<T> result) {
    if (!result.ok()) throw std::runtime_error(result.error().message);
    return std::move(result).value();
}

void benchmark_history() {
    constexpr std::size_t n = 100000;
    LinkedStack<std::size_t> stack;
    measure("stack_push", n, [&] {
        for (std::size_t i = 0; i < n; ++i) stack.push(i);
    });
    measure("stack_pop", n, [&] {
        for (std::size_t i = n; i > 0; --i)
            if (checked(stack.pop()) != i - 1) throw std::runtime_error("stack order");
    });

    auto tree = checked(graph::VersionTree::create_root());
    measure("graph_append", n, [&] {
        for (std::size_t i = 0; i < n; ++i) checked(tree.add_version({}));
    });
    measure("graph_relate_root_to_tip", n, [&] {
        if (checked(tree.relate(tree.root_id(), tree.head_version_id())).distance != n)
            throw std::runtime_error("graph distance");
    });
}

void benchmark_workspace(std::size_t files) {
    Scratch scratch;
    WorkspaceOptions options;
    options.root = scratch.path / "work";
    options.state_dir = scratch.path / "state";
    options.device_id = new_id();
    fs::create_directory(options.root);
    for (std::size_t i = 0; i < files; ++i) {
        std::ofstream file(options.root / std::to_string(i), std::ios::binary);
        file.exceptions(std::ios::badbit | std::ios::failbit);
        file << std::string(1024, 'a') << i;
        file.close();
    }
    std::unique_ptr<Workspace> ws;
    measure("workspace_adopt", files, [&] { ws = checked(Workspace::open(options)); });
    measure("workspace_snapshot", files, [&] {
        if (checked(ws->snapshot()).entries.size() != files) throw std::runtime_error("snapshot count");
    });
    ws.reset();
    measure("workspace_reopen", files, [&] { ws = checked(Workspace::open(options)); });
    measure("workspace_replay_head", files, [&] {
        if (checked(ws->files_at(ws->head_version_id())).size() != files) throw std::runtime_error("file count");
    });
}
} // namespace

int main(int argc, char** argv) try {
    const auto count = argc == 2 ? std::stoul(argv[1]) : 1000UL;
    if (argc > 2 || count == 0 || count > 100000) throw std::runtime_error("usage: cv_bench [files 1..100000]");
    std::cout << "phase,items,milliseconds\n";
    benchmark_history();
    benchmark_workspace(count);
    return 0;
} catch (const std::exception& e) {
    std::cerr << "cv_bench: " << e.what() << '\n';
    return 1;
}
