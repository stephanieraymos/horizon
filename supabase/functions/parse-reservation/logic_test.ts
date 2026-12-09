import { assertEquals } from "jsr:@std/assert@1"
import {
  CALL_TIMEOUT_MS, classifyAbort, classifyAnthropic, LONG_PASTE_CHARS, MAX_TEXT_CHARS, parseRequest, parseResponse, reserveOutcome,
  STATUS, TOOL, userContent,
} from "./logic.ts"

const toolBody = (items: unknown, stop = "tool_use") => ({
  stop_reason: stop,
  content: [{ type: "thinking", thinking: "" }, { type: "tool_use", name: "draft_reservations", input: { items } }],
})

Deno.test("parseRequest keeps only the text and valid trip dates", () => {
  const r = parseRequest(JSON.stringify({ text: "  Hotel  ", trip_start: "2027-03-22", trip_end: "2027-02-30", extra: "x" }))
  assertEquals(r, { ok: true, req: { text: "Hotel", tripStart: "2027-03-22", tripEnd: null } })
  assertEquals(parseRequest("{}"), { ok: false, code: "bad_input" })
  assertEquals(parseRequest("nope"), { ok: false, code: "bad_input" })
  assertEquals(parseRequest(JSON.stringify({ text: "a".repeat(MAX_TEXT_CHARS + 1) })), { ok: false, code: "too_large" })
})

Deno.test("userContent wraps the text and adds trip dates only when known", () => {
  assertEquals(userContent({ text: "x", tripStart: null, tripEnd: null }), "<pasted_text>\nx\n</pasted_text>")
  assertEquals(userContent({ text: "x", tripStart: "2027-03-22", tripEnd: null }).startsWith("Trip dates: 2027-03-22 to unknown."), true)
})

Deno.test("the tool schema has no price or availability field", () => {
  const s = JSON.stringify(TOOL)
  for (const w of ["price", "cost", "total", "availab", "fee"]) assertEquals(s.includes(w), false, w)
})

Deno.test("parseResponse validates every field and never fills a gap", () => {
  const out = parseResponse(toolBody([
    {
      type: "flight", title: " UA 123 ", confirmation_number: "ABC123", start_date: "2027-03-22", start_time: "08:05",
      end_date: "2027-13-01", end_time: "25:00", address: null,
      details: { airline: "United", flight_number: "UA 123", depart_airport: "SFO", arrive_airport: "", price: "$300" },
      price: 300,
    },
    { type: "spaceship", title: null, confirmation_number: null, start_date: null, start_time: null, end_date: null, end_time: null, address: null, details: {} },
    "junk",
  ]))
  assertEquals(out, {
    items: [
      {
        type: "flight", title: "UA 123", confirmation_number: "ABC123", start_date: "2027-03-22", start_time: "08:05",
        end_date: null, end_time: null, address: null,
        details: { airline: "United", flight_number: "UA 123", depart_airport: "SFO" },
      },
      { type: "other", title: null, confirmation_number: null, start_date: null, start_time: null, end_date: null, end_time: null, address: null, details: {} },
    ],
  })
})

Deno.test("parseResponse fails on refusal, truncation or a missing tool call", () => {
  assertEquals(parseResponse(toolBody([], "refusal")), { fail: "refused" })
  assertEquals(parseResponse(toolBody([], "max_tokens")), { fail: "one_at_a_time" })
  assertEquals(parseResponse({ stop_reason: "end_turn", content: [{ type: "text", text: "hi" }] }), { fail: "upstream" })
  assertEquals(parseResponse(toolBody([])), { items: [] })
})

Deno.test("classifyAnthropic maps exhausted credits and overload", () => {
  assertEquals(classifyAnthropic(402, ""), "credits_exhausted")
  assertEquals(classifyAnthropic(400, '{"error":{"message":"Your credit balance is too low"}}'), "credits_exhausted")
  assertEquals(classifyAnthropic(529, ""), "try_later")
  assertEquals(classifyAnthropic(429, ""), "try_later")
  assertEquals(classifyAnthropic(400, "bad"), "upstream")
})

Deno.test("throttle and one-at-a-time codes have their statuses", () => {
  assertEquals(STATUS.rate_limited, 429)
  assertEquals(STATUS.one_at_a_time, 422)
  assertEquals(STATUS.unauthorized, 401)
})

Deno.test("reserveOutcome: only an allowed family under both caps goes ahead", () => {
  assertEquals(reserveOutcome("ok"), null)
  assertEquals(reserveOutcome("not_allowed"), "not_available")
  assertEquals(reserveOutcome("user_limit"), "rate_limited")
  assertEquals(reserveOutcome("global_limit"), "rate_limited")
  assertEquals(reserveOutcome(true), "try_later")
  assertEquals(reserveOutcome(null), "try_later")
  assertEquals(STATUS.not_available, 403)
})

Deno.test("an aborted call on a long paste asks for one booking at a time", () => {
  assertEquals(classifyAbort(LONG_PASTE_CHARS + 1), "one_at_a_time")
  assertEquals(classifyAbort(MAX_TEXT_CHARS), "one_at_a_time")
  assertEquals(classifyAbort(800), "try_later")
  // The abort must fire before the function's own wall clock limit.
  assertEquals(CALL_TIMEOUT_MS < 60000, true)
})
