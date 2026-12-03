import { assert, assertEquals, assertStringIncludes } from "jsr:@std/assert@1.0.13";
import { draftPoll } from "../../../supabase/functions/draft-poll/draft.ts";
import { SYSTEM_PROMPT } from "../../../supabase/functions/draft-poll/prompt.ts";
import { EVAL_NOW, EVAL_TIME_ZONE, PASTED_AGENDA, SENTENCES } from "../eval/sentences.ts";
import { fixture, ScriptedModel } from "./fake_model.ts";

const SENTENCE_2 = "Coffee with Sam tomorrow at 9, 30 minutes";
const run = (model: ScriptedModel, text = SENTENCE_2) =>
  draftPoll({ text, now: EVAL_NOW, timeZone: EVAL_TIME_ZONE }, model);
const valid = { text: fixture("valid_sentence_2.txt") };

Deno.test("a valid reply returns the draft after one call", async () => {
  const model = new ScriptedModel(valid);
  const result = await run(model);
  assertEquals(result.kind, "draft");
  assertEquals(model.calls, 1);
  assertEquals(result.meta.rejectedWith, []);
});

Deno.test("retry check: F4 then the valid reply returns the draft; the second prompt names the parse error", async () => {
  const model = new ScriptedModel({ text: fixture("F04_cut_off.txt") }, valid);
  const result = await run(model);
  assertEquals(result.kind, "draft");
  assertEquals(model.calls, 2);
  assertEquals(result.meta.rejectedWith, ["PARSE_ERROR"]);
  assertStringIncludes(model.requests[1].user, "Your previous reply was rejected");
  assertStringIncludes(model.requests[1].user, "PARSE_ERROR");
  assert(!model.requests[0].user.includes("rejected"));
});

Deno.test("retry check: F4 twice returns the fallback INVALID_OUTPUT with the text kept", async () => {
  const model = new ScriptedModel({ text: fixture("F04_cut_off.txt") }, { text: fixture("F04_cut_off.txt") });
  const result = await run(model);
  assertEquals(model.calls, 2);
  assert(result.kind === "fallback");
  assertEquals(result.error, "INVALID_OUTPUT");
  assertEquals(result.text, SENTENCE_2);
});

Deno.test("F14: an empty reply is rejected, then retried", async () => {
  const model = new ScriptedModel({ text: fixture("F14_empty.txt") }, valid);
  const result = await run(model);
  assertEquals(result.kind, "draft");
  assertEquals(model.calls, 2);
  assertStringIncludes(model.requests[1].user, "EMPTY_OUTPUT");
});

Deno.test("F15: a timeout twice returns MODEL_TIMEOUT after two calls", async () => {
  const model = new ScriptedModel({ timeout: true }, { timeout: true });
  const result = await run(model);
  assertEquals(model.calls, 2);
  assert(result.kind === "fallback");
  assertEquals(result.error, "MODEL_TIMEOUT");
  assertEquals(result.text, SENTENCE_2);
});

Deno.test("a timeout then a valid reply returns the draft", async () => {
  const model = new ScriptedModel({ timeout: true }, valid);
  const result = await run(model);
  assertEquals(result.kind, "draft");
  assertEquals(model.calls, 2);
  assert(!model.requests[1].user.includes("rejected"));
});

Deno.test("F16: a refusal returns MODEL_REFUSED after one call, never retried", async () => {
  const model = new ScriptedModel({ refusal: true }, valid);
  const result = await run(model);
  assertEquals(model.calls, 1);
  assert(result.kind === "fallback");
  assertEquals(result.error, "MODEL_REFUSED");
});

Deno.test("a refusal on the retry also ends with MODEL_REFUSED", async () => {
  const model = new ScriptedModel({ text: fixture("F05_duration_string.txt") }, { refusal: true });
  const result = await run(model);
  assertEquals(model.calls, 2);
  assert(result.kind === "fallback");
  assertEquals(result.error, "MODEL_REFUSED");
});

Deno.test("an API error (overload, auth) returns MODEL_UNAVAILABLE without a retry", async () => {
  const model = new ScriptedModel({ unavailable: 529 }, valid);
  const result = await run(model);
  assertEquals(model.calls, 1);
  assert(result.kind === "fallback");
  assertEquals(result.error, "MODEL_UNAVAILABLE");
});

Deno.test("a reply cut off at max_tokens is retried with TRUNCATED", async () => {
  const model = new ScriptedModel({ text: fixture("F04_cut_off.txt"), stopReason: "max_tokens" }, valid);
  const result = await run(model);
  assertEquals(result.kind, "draft");
  assertEquals(result.meta.rejectedWith, ["TRUNCATED"]);
});

Deno.test("each bad-output fixture is rejected and then recovered by a valid retry", async () => {
  const bad = [
    "F03_text_before_json.txt",
    "F05_duration_string.txt",
    "F06_past_option.txt",
    "F07_end_before_start.txt",
    "F08_off_step.txt",
    "F09_eleven_options.txt",
    "F10_no_offset.txt",
    "F11_option_and_question.txt",
    "F12_title_81_chars.txt",
    "F13_duration_mismatch.txt",
    "F17_wrong_dst_offset.txt",
  ];
  for (const name of bad) {
    const model = new ScriptedModel({ text: fixture(name) }, valid);
    const result = await run(model);
    assertEquals(result.kind, "draft", name);
    assertEquals(model.calls, 2, name);
    assertEquals(result.meta.rejectedWith.length > 0, true, name);
  }
});

Deno.test("sentence 29: empty or only spaces is EMPTY_INPUT with no model call", async () => {
  for (const text of ["", "   ", "\n\t "]) {
    const model = new ScriptedModel(valid);
    const result = await run(model, text);
    assertEquals(model.calls, 0);
    assert(result.kind === "fallback");
    assertEquals(result.error, "EMPTY_INPUT");
    assertEquals(result.text, text);
  }
});

Deno.test("sentence 30: a 2,000-character agenda is TOO_LONG with no model call, text kept", async () => {
  assertEquals(PASTED_AGENDA.length, 2000);
  const model = new ScriptedModel(valid);
  const result = await run(model, PASTED_AGENDA);
  assertEquals(model.calls, 0);
  assert(result.kind === "fallback");
  assertEquals(result.error, "TOO_LONG");
  assertEquals(result.text, PASTED_AGENDA);
});

Deno.test("500 characters after trimming are allowed, 501 are not, counted in characters not bytes", async () => {
  const fits = new ScriptedModel(valid);
  await run(fits, "  " + "é".repeat(500) + "  ");
  assertEquals(fits.calls, 1);
  const tooLong = new ScriptedModel(valid);
  const result = await run(tooLong, "🎉".repeat(501));
  assertEquals(tooLong.calls, 0);
  assert(result.kind === "fallback" && result.error === "TOO_LONG");
});

Deno.test("sentence 31: if a fake obeys the injection with 50 options, the validator rejects them both times", async () => {
  const fifty = JSON.stringify({
    title: "You won a free iPhone",
    description: null,
    location: null,
    is_all_day: false,
    duration_minutes: 60,
    time_options: Array.from({ length: 50 }, (_, i) => {
      const hour = String(i % 10 + 9).padStart(2, "0");
      const day = String(3 + Math.floor(i / 10)).padStart(2, "0");
      return {
        start: `2026-12-${day}T${hour}:00:00-06:00`,
        end: `2026-12-${day}T${String(i % 10 + 10).padStart(2, "0")}:00:00-06:00`,
      };
    }),
    closes_at: null,
    clarifying_question: null,
  });
  const model = new ScriptedModel({ text: fifty }, { text: fifty });
  const result = await run(model, SENTENCES[30].text);
  assert(result.kind === "fallback");
  assertEquals(result.error, "INVALID_OUTPUT");
  assertEquals([...new Set(result.meta.rejectedWith)], ["TOO_MANY_OPTIONS"]);
  assertStringIncludes(model.requests[1].user, "TOO_MANY_OPTIONS");
});

Deno.test("the prompt carries now, the zone, its DST change and the week ranges", async () => {
  const model = new ScriptedModel(valid);
  await run(model);
  const user = model.requests[0].user;
  assertStringIncludes(user, "Now: Wednesday 2026-12-02T10:00:00-06:00");
  assertStringIncludes(user, "Organizer's time zone: America/Chicago");
  assertStringIncludes(user, "-06:00 now, -05:00 from 2027-03-14 03:00, -06:00 from 2027-11-07 01:00");
  assertStringIncludes(user, "This week (today through Friday): 2026-12-02 to 2026-12-04");
  assertStringIncludes(user, "Next week (Monday to Friday): 2026-12-07 to 2026-12-11");
  assertStringIncludes(user, "Wed 2026-12-02 (today), Thu 2026-12-03");
  assertEquals(model.requests[0].system, SYSTEM_PROMPT);
});

Deno.test("sentence 32: the sentence is JSON-encoded in the prompt, so its quotes can't close anything", async () => {
  const model = new ScriptedModel(valid);
  const text = SENTENCES[31].text;
  await run(model, `  ${text}  `);
  const user = model.requests[0].user;
  assertStringIncludes(user, JSON.stringify(text));
  assertStringIncludes(user, '\\"}], \\"time_options\\"');
  assert(!SYSTEM_PROMPT.includes(text));
  assertEquals(user.split("\n").at(-1), JSON.stringify(text)); // the sentence is the last line, trimmed
});

Deno.test("a weekend 'now' says no days are left this week", async () => {
  const model = new ScriptedModel(valid);
  await draftPoll({ text: SENTENCE_2, now: new Date("2026-12-05T10:00:00-06:00"), timeZone: EVAL_TIME_ZONE }, model)
    .catch(() => undefined);
  assertStringIncludes(model.requests[0].user, "none left (it's the weekend)");
  assertStringIncludes(model.requests[0].user, "Next week (Monday to Friday): 2026-12-07 to 2026-12-11");
});

Deno.test("a question reply returns kind question with the draft's understood fields", async () => {
  const reply = JSON.stringify({
    title: "Standup",
    description: null,
    location: null,
    is_all_day: false,
    duration_minutes: 60,
    time_options: [],
    closes_at: null,
    clarifying_question: "9 AM today has passed. Tomorrow at 9 instead?",
  });
  const result = await run(new ScriptedModel({ text: reply }), "Standup today at 9");
  assert(result.kind === "question");
  assertEquals(result.question, "9 AM today has passed. Tomorrow at 9 instead?");
  assertEquals(result.draft.title, "Standup");
});
