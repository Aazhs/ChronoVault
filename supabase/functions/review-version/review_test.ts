// deno test supabase/functions/review-version/review_test.ts
import { assertEquals, assertThrows } from "jsr:@std/assert@1";
import { buildPrompt, MAX_LINES_PER_FILE, parseModelOutput, parseRequest } from "./review.ts";

const ws = "11111111-1111-4111-8111-111111111111";
const a = "22222222-2222-4222-8222-222222222222";
const b = "33333333-3333-4333-8333-333333333333";

Deno.test("parseRequest validates ids and clamps files", () => {
  assertThrows(() => parseRequest({}), Error, "workspace_id");
  assertThrows(
    () => parseRequest({ workspace_id: ws, from_version_id: a, to_version_id: a, files: [] }),
    Error,
    "different",
  );
  const lines = Array.from({ length: MAX_LINES_PER_FILE + 50 }, (_, i) => `+line ${i}`);
  const r = parseRequest({
    workspace_id: ws,
    from_version_id: a,
    to_version_id: b,
    files: [
      { path: "a.md", status: "modified", lines },
      { path: "bad", status: "exploded" },
      "junk",
    ],
  });
  assertEquals(r.files.length, 1);
  assertEquals(r.files[0].lines!.length, MAX_LINES_PER_FILE);
  assertEquals(r.files[0].truncated, true);
});

Deno.test("buildPrompt marks renames and truncation", () => {
  const p = buildPrompt({
    workspace_id: ws,
    from_version_id: a,
    to_version_id: b,
    files: [{ path: "new.md", old_path: "old.md", status: "renamed", lines: [], truncated: true }],
  });
  assertEquals(p.includes("RENAMED old.md -> new.md (truncated)"), true);
});

Deno.test("parseModelOutput validates and normalises", () => {
  assertThrows(() => parseModelOutput("not json"), Error, "invalid JSON");
  assertThrows(() => parseModelOutput("{}"), Error, "missing");
  const r = parseModelOutput(JSON.stringify({
    summary: "s",
    recommendation: "keep newer",
    changes: [{ path: "a", description: "d" }, { nope: 1 }],
    risks: [{ severity: "critical", description: "x" }],
  }));
  assertEquals(r.changes.length, 1);
  assertEquals(r.risks[0].severity, "low");
});
