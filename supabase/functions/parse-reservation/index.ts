import "jsr:@supabase/functions-js/edge-runtime.d.ts"
import { createClient } from "jsr:@supabase/supabase-js@2"
import {
  CALL_TIMEOUT_MS, classifyAbort, classifyAnthropic, MODEL, parseRequest, parseResponse, reserveOutcome, STATUS, SYSTEM, TOOL,
  userContent,
} from "./logic.ts"
import type { ErrCode } from "./logic.ts"

// parse-reservation (horizon#17): pasted confirmation text -> DRAFT trip reservations. Writes nothing;
// the app lists the drafts and saves only the ones she confirms. Only families on
// fam_ai_allowed_families (open sign-up gives every account its own family, so a family row proves
// nothing), capped per user and globally per UTC day; fam_horizon_ai_draft_reserve decides. Sends the
// model just the pasted text and the trip's dates. Errors are always { code } (never upstream or
// model text). Needs the ANTHROPIC_API_KEY secret (shared with parse-capture).

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { "Content-Type": "application/json" } })
}
function fail(code: ErrCode): Response {
  return json({ code }, STATUS[code])
}
function isAbort(e: unknown): boolean {
  const name = (e as { name?: string })?.name
  return name === "TimeoutError" || name === "AbortError"
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return fail("bad_input")

  const caller = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } } })
  const { data: u, error: uErr } = await caller.auth.getUser()
  if (uErr || !u?.user) return fail("unauthorized")

  const declared = Number(req.headers.get("content-length") ?? 0)
  if (declared > 24 * 1024) return fail("too_large")
  let raw: string
  try { raw = await req.text() } catch { return fail("bad_input") }
  const parsed = parseRequest(raw)
  if (!parsed.ok) return fail(parsed.code)

  const key = Deno.env.get("ANTHROPIC_API_KEY")
  if (!key) return fail("upstream")

  // The allowlist and both daily caps live in the database. Counted only once the request is valid.
  const { data: reserved, error: tErr } = await caller.rpc("fam_horizon_ai_draft_reserve")
  if (tErr) return fail("try_later")
  const refused = reserveOutcome(reserved)
  if (refused) return fail(refused)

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
      signal: AbortSignal.timeout(CALL_TIMEOUT_MS),
    })
  } catch (e) {
    // The abort fires well before max_tokens can be reached, so a long paste ends here.
    return fail(isAbort(e) ? classifyAbort(parsed.req.text.length) : "try_later")
  }

  if (!resp.ok) {
    const text = await resp.text().catch(() => "")
    return fail(classifyAnthropic(resp.status, text))
  }
  let body: unknown
  try { body = await resp.json() } catch (e) {
    return fail(isAbort(e) ? classifyAbort(parsed.req.text.length) : "upstream")
  }
  const out = parseResponse(body)
  if ("fail" in out) return fail(out.fail)
  return json(out)
})
