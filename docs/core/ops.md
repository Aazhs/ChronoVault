# Operation engine (CV-02)

Headers: `core/include/chronovault/ops/` (`linked_stack.h`, `command.h`, `engine.h`).
Library: `cv_ops` (links `cv_foundation`). Tests: `core/tests/ops/`, run with `ctest -R ops`.

## Custom undo/redo stacks

`LinkedStack<T>` is a hand-written doubly-linked stack. It does not use
`std::stack`, `std::list`, `std::deque` or `std::vector`. Each node owns the node
below it through a `unique_ptr` and keeps a non-owning pointer to the node above.

| Operation | Cost | Notes |
|---|---|---|
| `push(v)` | O(1) | Returns true if the capacity limit dropped the oldest entry. |
| `pop()` / `peek()` | O(1) | Empty gives `ErrorCode::stack_underflow`, with no exception and no UB. |
| `size()`, `empty()` | O(1) | |
| drop oldest (capacity) | O(1) | Uses the back link to unlink the bottom node. |
| `clear()`, destructor | O(n) | Iterative, so a very deep stack cannot overflow the call stack. |
| iteration | O(n) | `begin()..end()` walks top to bottom. |

`UndoStack` and `RedoStack` are distinct types over `LinkedStack<StackEntry>`.
`StackEntry` holds the original `Operation` and, for redo entries, the id of the
inverse operation that produced it. Capacity 0 means unbounded
(`EngineOptions::stack_capacity`).

## Commands

`Command` (command.h) has `apply()` and `revert()`. Factories: `make_create_command`,
`make_edit_command`, `make_rename_command` (kind `rename` or `move`),
`make_delete_command`, `make_restore_command`. They work on `IWorkspaceFs&` and
`IContentStore&`.

- Prior content is stored in the content store before any mutation, so `revert()`
  never depends on the old bytes still being in the workspace.
- Preconditions: create gives `already_exists` if the path exists. Edit, delete and
  rename give `not_found` if the source is missing. A rename gives `already_exists`
  if the target exists, and `invalid_argument` if source equals target. Paths are
  validated with `normalize_relative_path`, so traversal gives `path_outside_workspace`.
- Revert never overwrites newer data. Reverting a delete fails with `already_exists` if
  something now occupies the path.
- After `apply()`, `before_hash()` and `after_hash()` are available. Both are the
  content hash for rename/move.

## OperationEngine

```cpp
OperationEngine(IWorkspaceFs&, IContentStore&, std::string workspace_id,
                std::string device_id, HistoryHooks = {}, EngineOptions = {});
Result<Operation> execute(const OperationRequest&);
Result<Operation> undo();
Result<Operation> redo();
bool can_undo() const;  bool can_redo() const;
std::size_t undo_size() const;  std::size_t redo_size() const;
StackState stack_state() const;               // to_json(StackState) matches the contract
Json serialize_stacks() const;
Status load_stacks(const Json&);
```

All methods take one mutex. Hooks run under that lock and must not call back into the engine.

### Operation record

`execute` produces an immutable `Operation` with new UUIDs for `id` and `version_id`.
`workspace_id` and `device_id` come from the constructor. `before_hash` and `after_hash`
are the content hashes (null when the file did not exist before, or after a delete).
`created_at` is `now_rfc3339()`. `lamport` is monotonic and `idempotency_key` is
`"<device_id>:<lamport>"`. `parent_version_id` comes from the `head_version` hook.
If the workspace is left untouched by a failure, no operation or stack entry is recorded.

### HistoryHooks

| Hook | Default when empty |
|---|---|
| `head_version()` | No head, so `parent_version_id` is null. |
| `next_lamport()` | Engine-local counter 1, 2, 3, ... |
| `on_applied(const Operation&)` | No-op. If it fails, the command is reverted and the error is returned. |
| `content_hash_at(version_id, path)` | `ErrorCode::unsupported` (restore unavailable). It returns `nullopt` if the path is absent in that version, which gives `not_found`. |

`restore` requires a valid `restore_from_version_id`. It writes the blob returned by
`content_hash_at` (which must be in the content store).

### Undo and redo semantics

History is never destroyed. Every undo and redo is a new `Operation`.

- `execute` pushes the operation on the undo stack and clears the redo stack. A failed
  execute changes neither stack.
- `undo` pops the undo top, applies its inverse as a new operation with
  `reverts_operation_id = <undone id>`, and pushes the original on the redo stack.
  - create is undone by a delete.
  - edit is undone by an edit back to `before_hash`.
  - rename/move is undone by the reverse rename.
  - delete is undone by a create from `before_hash`.
  - restore is undone by an edit back to the prior content, or a delete if the file did not exist.
- `redo` pops the redo top, re-applies it as a new operation with
  `reverts_operation_id = <id of the inverse op>`, and pushes the original back on the undo stack.
- Empty stack gives `stack_underflow`. If applying fails (for example the path was
  changed outside the engine, or `on_applied` fails), the workspace and both stacks are
  unchanged.

### Persistence

`serialize_stacks()` returns
`{"version":1,"lamport":N,"undo":[...],"redo":[...]}`, top first. Each entry is
`{"operation": <Operation>, "inverse_operation_id"?: uuid}`. `load_stacks` validates the
shape: version, canonical paths, content hashes required by each kind, uuid fields. Any
problem gives `serialization_error` and leaves the current stacks untouched. After a
load, the local lamport counter is raised to the highest lamport seen. Undo and redo
after a restart need the blobs to still be in the content store.
