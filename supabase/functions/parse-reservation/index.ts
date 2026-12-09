import "jsr:@supabase/functions-js/edge-runtime.d.ts"
import { createClient } from "jsr:@supabase/supabase-js@2"
import { classifyAnthropic, MODEL, parseRequest, parseResponse, STATUS, SYSTEM, TOOL, userContent } from "./logic.ts"
import type { ErrCode } from "./logic.ts"

// parse-reservation (horizon#17): pasted confirmation text -> DRAFT trip reservations. Writes nothing;
// the app lists the drafts and saves only the ones she confirms. Family members only (open sign-up
// must not spend the key), throttled per user per day (fam_horizon_ai_draft_reserve). Sends the
// model just the pasted text and the trip's dates. Errors are always { code } (never upstream or
// model text). Needs the ANTHROPIC_API_KEY secret (shared with parse-capture).

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { "Content-Type": "application/json" } })
}
function fail(code: ErrCode): Response {
  return json({ code }, STATUS[code])
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return fail("bad_input")

  const caller = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } } })
  const { data: u, error: uErr } = await caller.auth.getUser()
  if (uErr || !u?.user) return fail("unauthorized")
  // Signed in is not enough: the family project allows sign-up. No family row = no model call.
  const { data: familyID, error: fErr } = await caller.rpc("fam_current_family_id")
  if (fErr || !familyID) return fail("unauthorized")

  const declared = Number(req.headers.get("content-length") ?? 0)
  if (declared > 24 * 1024) return fail("too_large")
  let raw: string
  try { raw = await req.text() } catch { return fail("bad_input") }
  const parsed = parseRequest(raw)
  if (!parsed.ok) return fail(parsed.code)

  const key = Deno.env.get("ANTHROPIC_API_KEY")
  if (!key) return fail("upstream")

  // Counted only once the request is valid; false = today's allowance is spent.
  const { data: allowed, error: tErr } = await caller.rpc("fam_horizon_ai_draft_reserve")
  if (tErr) return fail("try_later")
  if (allowed !== true) return fail("rate_limited")

  let resp: Response
  try {
    // tool_choice stays auto: claude-sonnet-5-5 returns 400 for a forced tool_choice. The tool_use
    // block is required in parseResponse instead.
    resp = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: { "x-api-key": key, "anthropic-version": "2023-06-01", "content-type": "application/json" },
      body: JSON.stringify({
        model: MODEL, max_tokens: 12000, system: SYSTEM,
        thinking: { type: "adaptive" }, output_config: { effort: "low" },
        tools: [TOOL], tool_choice: { type: "auto" },
        messages: [{ role: "user", content: userContent(parsed.req) }],
      }),
      signal: AbortSignal.timeout(45000),
    })
  } catch { return fail("try_later") }

  if (!resp.ok) {
    const text = await resp.text().catch(() => "")
    return fail(classifyAnthropic(resp.status, text))
  }
  let body: unknown
  try { body = await resp.json() } catch { return fail("upstream") }
  const out = parseResponse(body)
  if ("fail" in out) return fail(out.fail)
  return json(out)
})
