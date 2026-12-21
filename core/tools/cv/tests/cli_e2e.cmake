# End-to-end test for the cv CLI (CV-17). Portable: runs with `cmake -P` on
# Windows, macOS and Linux. Drives two "devices" and a folder sync server
# through the real binary and the real shared library.
#
#   cmake -DCV=<path to cv> -DWORK=<scratch dir> -P cli_e2e.cmake

cmake_minimum_required(VERSION 3.24)  # modern if() semantics (CMP0054)

if(NOT CV OR NOT WORK)
    message(FATAL_ERROR "pass -DCV=<cv binary> -DWORK=<scratch dir>")
endif()

file(REMOVE_RECURSE "${WORK}")
set(A "${WORK}/device-a")
set(B "${WORK}/device-b")
set(SERVER "${WORK}/server")
file(MAKE_DIRECTORY "${A}" "${B}")
set(WS_ID "11111111-2222-4333-8444-555555555555")

# cv_run(<dir> <expected exit code> OUT <var> ARGS ...)
function(cv_run dir expect)
    cmake_parse_arguments(R "" "OUT" "ARGS" ${ARGN})
    execute_process(COMMAND "${CV}" -C "${dir}" ${R_ARGS}
        RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT rc STREQUAL "${expect}")
        message(FATAL_ERROR "cv ${R_ARGS} in ${dir}: exit ${rc}, expected ${expect}\nstdout:\n${out}\nstderr:\n${err}")
    endif()
    if(R_OUT)
        set(${R_OUT} "${out}" PARENT_SCOPE)
    endif()
endfunction()

function(expect_match text regex what)
    if(NOT text MATCHES "${regex}")
        message(FATAL_ERROR "${what}: output does not match '${regex}':\n${text}")
    endif()
endfunction()

function(expect_file path content)
    file(READ "${path}" got)
    if(NOT got STREQUAL "${content}")
        message(FATAL_ERROR "${path}: expected '${content}', got '${got}'")
    endif()
endfunction()

# ---- not initialized / usage --------------------------------------------------
cv_run("${A}" 2 ARGS status)
cv_run("${A}" 64 ARGS frobnicate)

# ---- init adopts existing files ---------------------------------------------------
file(WRITE "${A}/README.md" "hello\n")
cv_run("${A}" 0 OUT out ARGS init --workspace-id ${WS_ID})
expect_match("${out}" "Initialized ChronoVault workspace ${WS_ID}.*1 existing file recorded" "init")
cv_run("${A}" 0 OUT out ARGS init)
expect_match("${out}" "Already initialized" "re-init")
cv_run("${A}" 0 OUT out ARGS --json info)
string(JSON ws GET "${out}" workspace_id)
string(JSON versions GET "${out}" version_count)
if(NOT ws STREQUAL WS_ID OR NOT versions EQUAL 2)
    message(FATAL_ERROR "info: workspace ${ws}, versions ${versions}")
endif()

# ---- operations, undo, redo ---------------------------------------------------------
cv_run("${A}" 0 OUT out ARGS exec create notes.txt --text "v1")
expect_match("${out}" "recorded create notes.txt" "create")
expect_file("${A}/notes.txt" "v1")
cv_run("${A}" 0 OUT out ARGS --json log)
string(JSON v1 GET "${out}" head)
cv_run("${A}" 0 ARGS exec edit notes.txt --text "v2")
cv_run("${A}" 0 OUT out ARGS undo)
expect_match("${out}" "undo: recorded edit notes.txt" "undo")
expect_file("${A}/notes.txt" "v1")
cv_run("${A}" 0 ARGS redo)
expect_file("${A}/notes.txt" "v2")
cv_run("${A}" 0 ARGS exec rename notes.txt docs/notes.txt)
cv_run("${A}" 0 OUT out ARGS status)
expect_match("${out}" "undo/redo  3 / 0" "status stacks")
cv_run("${A}" 0 OUT out ARGS log)
expect_match("${out}" "\\* [0-9a-f]+ \\(HEAD, main\\)  rename notes.txt -> docs/notes.txt" "log")

# ---- diff, branch, checkout, restore ---------------------------------------------------
string(SUBSTRING "${v1}" 0 8 v1_short)
cv_run("${A}" 0 OUT out ARGS diff ${v1_short})
expect_match("${out}" "-v1" "diff old line")
expect_match("${out}" "\\+v2" "diff new line")
cv_run("${A}" 0 OUT out ARGS branch experiment --from ${v1_short})
expect_match("${out}" "created branch experiment" "branch create")
cv_run("${A}" 0 OUT out ARGS branch)
expect_match("${out}" "\\* main" "branch list current")
expect_match("${out}" "experiment" "branch list new")

# Unrecorded local change blocks checkout (exit 10 = conflict) and is preserved.
file(WRITE "${A}/docs/notes.txt" "unsaved")
cv_run("${A}" 10 ARGS checkout experiment)
expect_file("${A}/docs/notes.txt" "unsaved")
file(WRITE "${A}/docs/notes.txt" "v2")
cv_run("${A}" 0 OUT out ARGS checkout experiment)
expect_match("${out}" "HEAD is now ${v1_short}" "checkout")
expect_file("${A}/notes.txt" "v1")
if(EXISTS "${A}/docs/notes.txt")
    message(FATAL_ERROR "checkout left docs/notes.txt behind")
endif()
cv_run("${A}" 0 ARGS checkout main)
expect_file("${A}/docs/notes.txt" "v2")
cv_run("${A}" 0 OUT out ARGS restore ${v1_short})
expect_match("${out}" "restored: restore notes.txt" "restore notes")
expect_match("${out}" "restored: delete docs/notes.txt" "restore delete")
expect_file("${A}/notes.txt" "v1")
cv_run("${A}" 8 ARGS restore ${v1_short})  # nothing left to restore: invalid_state
cv_run("${A}" 2 ARGS checkout ffffffff)      # unknown revision: not_found

cv_run("${A}" 0 OUT out ARGS snapshot)
expect_match("${out}" "snapshot [0-9a-f]+: 2 file\\(s\\)" "snapshot")
cv_run("${A}" 0 OUT out ARGS verify)
expect_match("${out}" "history OK" "verify")

# ---- two devices through a folder sync server ---------------------------------------------
cv_run("${A}" 0 OUT out ARGS sync --mock "${SERVER}")
expect_match("${out}" "pushed [1-9]" "push from A")
cv_run("${B}" 0 ARGS init --workspace-id ${WS_ID})
cv_run("${B}" 0 OUT out ARGS sync --mock "${SERVER}")
expect_match("${out}" "imported [1-9]" "B imports A's history")
cv_run("${A}" 0 OUT a_info ARGS --json log)
cv_run("${B}" 0 OUT b_info ARGS --json log)
string(JSON a_head GET "${a_info}" head)
string(JSON b_head GET "${b_info}" head)
if(NOT a_head STREQUAL b_head)
    message(FATAL_ERROR "after sync heads differ: A ${a_head} B ${b_head}")
endif()

# Both devices change the same head: the importer keeps the other side as a branch.
cv_run("${A}" 0 ARGS exec create from-a.txt --text "A")
cv_run("${B}" 0 ARGS exec create from-b.txt --text "B")
cv_run("${A}" 0 ARGS sync --mock "${SERVER}")
cv_run("${B}" 0 OUT out ARGS sync --mock "${SERVER}")
expect_match("${out}" "divergent history kept on branch conflict-" "conflict branch")
cv_run("${B}" 0 OUT out ARGS branch)
expect_match("${out}" "\\[conflict\\]" "conflict branch listed")
cv_run("${B}" 0 ARGS verify)

# ---- errors surface as exit codes and JSON ------------------------------------------------------
cv_run("${B}" 0 ARGS undo)
cv_run("${B}" 7 OUT out ARGS --json undo)  # stack_underflow
string(JSON code GET "${out}" error code)
if(NOT code STREQUAL "stack_underflow")
    message(FATAL_ERROR "expected stack_underflow JSON error, got ${out}")
endif()
cv_run("${B}" 5 ARGS exec create ../escape.txt --text x)  # path_outside_workspace

# ---- CV-14: editing recorded history on disk is detected -----------------------------------
set(HIST "${A}/.chronovault/history.json")
file(READ "${HIST}" original)
string(FIND "${original}" "\"path\":\"README.md\"" at)
if(at EQUAL -1)
    message(FATAL_ERROR "expected README.md operation in ${HIST}")
endif()
string(REPLACE "\"path\":\"README.md\"" "\"path\":\"README.txt\"" tampered "${original}")
file(WRITE "${HIST}" "${tampered}")
cv_run("${A}" 6 OUT out ARGS --json verify)  # integrity_failure, refused at open
string(JSON code GET "${out}" error code)
if(NOT code STREQUAL "integrity_failure")
    message(FATAL_ERROR "tampering not reported as integrity_failure: ${out}")
endif()
file(WRITE "${HIST}" "${original}")
cv_run("${A}" 0 OUT out ARGS verify)
expect_match("${out}" "hash chain intact" "verify after restoring the original history")

message(STATUS "cli_e2e: all checks passed")
