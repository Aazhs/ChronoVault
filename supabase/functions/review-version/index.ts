// Edge Function `review-version` (CV-13): opt-in AI Version Review.
//
// The client sends a minimized, size-limited diff of two versions (it never
// sends whole files, and withholds likely-secret files). This function:
//   1. authenticates the caller (Supabase JWT) and checks workspace membership,
//   2. returns a cached review (public.version_reviews) when one exists for the
//      same versions + provider + model + prompt version,
//   3. otherwise asks Gemini for structured JSON, validates it and caches it.
// The Gemini key lives only in the function's secrets. Output is advisory and
// never modifies files. Errors return {status:"failed"} with a reason.
import { createClient } from "npm:@supabase/supabase-js@2";
import {
  buildPrompt,
  parseModelOutput,
  parseRequest,
  PROMPT_VERSION,
  RESPONSE_SCHEMA,
  SYSTEM_PROMPT,
} from "./review.ts";

const PROVIDER = "google-gemini";
const MODEL = Deno.env.get("GEMINI_MODEL") ?? "gemini-3.5-flash";
const FALLBACK_MODEL = Deno.env.get("GEMINI_FALLBACK_MODEL") ?? "gemini-3.5-flash-lite";
const RETRYABLE = new Set([429, 500, 502, 503, 504]);

class ProviderError extends Error {
  constructor(message: string, readonly retryable: boolean) {
    super(message);
  }
}
const MAX_BODY_BYTES = 256 * 1024;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

function failed(message: string, status = 200): Response {
  return json({ status: "failed", error: message, provider: PROVIDER, model: MODEL, prompt_version: PROMPT_VERSION }, status);
}

/** Tries the primary model (with retries), then the fallback model. */
async function reviewWithGemini(prompt: string, apiKey: string) {
  let last: Error = new Error("No model available");
  for (const model of [MODEL, FALLBACK_MODEL]) {
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        return { model, result: await callGemini(model, prompt, apiKey) };
      } catch (e) {
        last = e as Error;
        const retryable = e instanceof ProviderError ? e.retryable : e instanceof DOMException;
        if (!retryable) break;
        await new Promise((r) => setTimeout(r, 800 * 2 ** attempt));
      }
    }
  }
  throw last;
}

async function callGemini(model: string, prompt: string, apiKey: string) {
  const url = `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 25_000);
  try {
    const res = await fetch(url, {
      method: "POST",
      signal: controller.signal,
      headers: { "Content-Type": "application/json", "x-goog-api-key": apiKey },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: SYSTEM_PROMPT }] },
        contents: [{ role: "user", parts: [{ text: prompt }] }],
        generationConfig: {
          temperature: 0.2,
          maxOutputTokens: 4096,
          responseMimeType: "application/json",
          responseSchema: RESPONSE_SCHEMA,
        },
      }),
    });
    if (!res.ok) {
      const detail = (await res.text()).slice(0, 300);
      throw new ProviderError(`Gemini returned HTTP ${res.status}: ${detail}`, RETRYABLE.has(res.status));
    }
    const data = await res.json();
    const text = data?.candidates?.[0]?.content?.parts?.map((p: { text?: string }) => p.text ?? "").join("");
    if (!text) {
      const reason = data?.promptFeedback?.blockReason ?? data?.candidates?.[0]?.finishReason ?? "empty response";
      throw new Error(`Gemini returned no review (${reason})`);
    }
    return parseModelOutput(text);
  } finally {
    clearTimeout(timer);
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return failed("Use POST", 405);

  const auth = req.headers.get("Authorization");
  if (!auth) return failed("Sign in to use AI review", 401);
  const raw = await req.text();
  if (raw.length > MAX_BODY_BYTES) return failed("The diff is too large to review", 413);

  let request;
  try {
    request = parseRequest(JSON.parse(raw));
  } catch (e) {
    return failed((e as Error).message, 400);
  }

  // A client acting as the caller: RLS applies to every query below.
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: auth } },
    auth: { persistSession: false },
  });
  const { data: userData, error: userError } = await supabase.auth.getUser();
  if (userError || !userData.user) return failed("Sign in to use AI review", 401);

  const { data: isMember, error: memberError } = await supabase.rpc("is_workspace_member", {
    ws: request.workspace_id,
    min_role: "viewer",
  });
  if (memberError || isMember !== true) return failed("You are not a member of this workspace", 403);

  const pair = {
    workspace_id: request.workspace_id,
    from_version_id: request.from_version_id,
    to_version_id: request.to_version_id,
    provider: PROVIDER,
    prompt_version: PROMPT_VERSION,
  };

  // Any completed review of this pair by either model is a cache hit.
  const { data: cached } = await supabase
    .from("version_reviews")
    .select("summary, changes, risks, recommendation, status, model, created_at")
    .match(pair)
    .in("model", [MODEL, FALLBACK_MODEL])
    .eq("status", "completed")
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (cached) {
    return json({ ...cached, cached: true, provider: PROVIDER, prompt_version: PROMPT_VERSION });
  }

  const apiKey = Deno.env.get("GEMINI_API_KEY");
  if (!apiKey) return failed("AI review is not configured on the server");

  let result, model;
  try {
    ({ result, model } = await reviewWithGemini(buildPrompt(request), apiKey));
  } catch (e) {
    return failed(e instanceof DOMException ? "The AI provider timed out" : (e as Error).message);
  }

  // Cache when allowed (editors+, and only for versions already synced;
  // the FK to versions rejects client-only ones such as the root).
  const { error: cacheError } = await supabase.from("version_reviews").insert({
    ...pair,
    model,
    status: "completed",
    summary: result.summary,
    changes: result.changes,
    risks: result.risks,
    recommendation: result.recommendation,
  });

  return json({
    status: "completed",
    cached: false,
    stored: !cacheError,
    provider: PROVIDER,
    model,
    prompt_version: PROMPT_VERSION,
    created_at: new Date().toISOString(),
    ...result,
  });
});
