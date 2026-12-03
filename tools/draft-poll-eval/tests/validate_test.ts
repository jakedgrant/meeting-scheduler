import { assert, assertEquals } from "jsr:@std/assert@1.0.13";
import { validateDraft } from "../../../supabase/functions/draft-poll/validate.ts";
import type { ValidationCode } from "../../../supabase/functions/draft-poll/types.ts";
import { fixture } from "./fake_model.ts";

const context = { nowMs: new Date("2026-12-02T10:00:00-06:00").getTime(), timeZone: "America/Chicago" };
const codes = (raw: string) => {
  const result = validateDraft(raw, context);
  return result.ok ? [] : [...new Set(result.errors.map((e) => e.code))];
};
const base = JSON.parse(fixture("valid_sentence_2.txt"));
const json = (changes: Record<string, unknown>) => JSON.stringify({ ...base, ...changes });
const one = (start: string, end: string) => [{ start, end }];

Deno.test("sentence 2's valid reply is accepted as is", () => {
  const result = validateDraft(fixture("valid_sentence_2.txt"), context);
  assert(result.ok);
  assertEquals(result.draft, base);
});

Deno.test("F1: code fences around the whole reply are stripped, then accepted", () => {
  const result = validateDraft(fixture("F01_code_fences.txt"), context);
  assert(result.ok);
  assertEquals(result.draft, base);
});

Deno.test("F2: an unknown field is dropped, then accepted", () => {
  const result = validateDraft(fixture("F02_extra_field.txt"), context);
  assert(result.ok);
  assertEquals("confidence" in result.draft, false);
  assertEquals(result.draft, base);
});

const rejections: Array<[string, ValidationCode[]]> = [
  ["F03_text_before_json.txt", ["NOT_JSON"]],
  ["F04_cut_off.txt", ["PARSE_ERROR"]],
  ["F05_duration_string.txt", ["WRONG_TYPE"]],
  ["F06_past_option.txt", ["PAST_OPTION"]],
  ["F07_end_before_start.txt", ["ENDS_BEFORE_START"]],
  ["F08_off_step.txt", ["OFF_STEP"]],
  ["F09_eleven_options.txt", ["TOO_MANY_OPTIONS"]],
  ["F10_no_offset.txt", ["NO_OFFSET"]],
  ["F11_option_and_question.txt", ["BOTH_SET"]],
  ["F12_title_81_chars.txt", ["TITLE_LENGTH"]],
  ["F13_duration_mismatch.txt", ["DURATION_MISMATCH"]],
  ["F14_empty.txt", ["EMPTY_OUTPUT"]],
  ["F17_wrong_dst_offset.txt", ["WRONG_OFFSET"]],
];
for (const [name, expected] of rejections) {
  Deno.test(`${name.slice(0, 3)}: rejected with ${expected.join(", ")}`, () => {
    assertEquals(codes(fixture(name)), expected);
  });
}

Deno.test("F17: the error names Chicago's offset on that date", () => {
  const result = validateDraft(fixture("F17_wrong_dst_offset.txt"), context);
  assert(!result.ok);
  assert(result.errors[0].message.includes("-05:00"), result.errors[0].message);
});

Deno.test("F17 corrected to -05:00 is accepted", () => {
  const fixed = fixture("F17_wrong_dst_offset.txt").replaceAll("-06:00", "-05:00");
  assert(validateDraft(fixed, context).ok);
});

Deno.test("only a fence around the whole reply is stripped", () => {
  assertEquals(codes("Here you go:\n```json\n" + fixture("valid_sentence_2.txt") + "\n```"), ["NOT_JSON"]);
  assertEquals(codes(fixture("valid_sentence_2.txt") + "\nHope that helps!"), ["PARSE_ERROR"]);
});

Deno.test("UTC 'Z' is the wrong offset for a Chicago draft", () => {
  assertEquals(codes(json({ time_options: one("2026-12-03T15:00:00Z", "2026-12-03T15:30:00Z") })), [
    "WRONG_OFFSET",
  ]);
});

Deno.test("timestamps need seconds, a real date and no stray fraction", () => {
  assertEquals(codes(json({ time_options: one("2026-12-03T09:00-06:00", "2026-12-03T09:30:00-06:00") })), [
    "BAD_TIMESTAMP",
  ]);
  assertEquals(codes(json({ time_options: one("2026-02-30T09:00:00-06:00", "2026-02-30T09:30:00-06:00") })), [
    "BAD_TIMESTAMP",
  ]);
  assertEquals(codes(json({ time_options: one("2026-12-03T09:00:00.5-06:00", "2026-12-03T09:30:00-06:00") })), [
    "BAD_TIMESTAMP",
  ]);
  assert(
    validateDraft(json({ time_options: one("2026-12-03T09:00:00.000-06:00", "2026-12-03T09:30:00-06:00") }), context)
      .ok,
  );
});

Deno.test("missing fields and non-objects are rejected", () => {
  const { clarifying_question: _, ...missing } = base;
  assertEquals(codes(JSON.stringify(missing)), ["MISSING_FIELD"]);
  assertEquals(codes("[1, 2]"), ["NOT_JSON"]);
  assertEquals(codes("{}"), ["MISSING_FIELD"]);
});

Deno.test("a question with no options is accepted; neither is rejected", () => {
  assert(
    validateDraft(json({ time_options: [], duration_minutes: null, clarifying_question: "Which day?" }), context).ok,
  );
  assertEquals(codes(json({ time_options: [] })), ["NEITHER_SET"]);
  assertEquals(codes(json({ time_options: [], clarifying_question: "  " })), ["QUESTION_LENGTH"]);
});

Deno.test("duration must be 15 to 480 and given when there are options", () => {
  assertEquals(
    codes(json({ duration_minutes: 10, time_options: one("2026-12-03T09:00:00-06:00", "2026-12-03T09:10:00-06:00") })),
    [
      "DURATION_RANGE",
      "OFF_STEP",
    ],
  );
  assertEquals(
    codes(json({ duration_minutes: 495, time_options: one("2026-12-03T09:00:00-06:00", "2026-12-03T17:15:00-06:00") })),
    [
      "DURATION_RANGE",
    ],
  );
  assertEquals(codes(json({ duration_minutes: null })), ["WRONG_TYPE"]);
  assertEquals(codes(json({ duration_minutes: 30.5 })), ["WRONG_TYPE"]);
});

Deno.test("an overnight option is fine", () => {
  assert(
    validateDraft(
      json({ duration_minutes: 120, time_options: one("2026-12-04T23:00:00-06:00", "2026-12-05T01:00:00-06:00") }),
      context,
    ).ok,
  );
});

Deno.test("all-day options run midnight to midnight with no duration", () => {
  const allDay = { is_all_day: true, duration_minutes: null };
  assert(
    validateDraft(
      json({ ...allDay, time_options: one("2026-12-12T00:00:00-06:00", "2026-12-13T00:00:00-06:00") }),
      context,
    ).ok,
  );
  assertEquals(
    codes(json({ ...allDay, time_options: one("2026-12-12T09:00:00-06:00", "2026-12-12T17:00:00-06:00") })),
    [
      "ALL_DAY_SHAPE",
    ],
  );
  assertEquals(
    codes(json({ is_all_day: true, time_options: one("2026-12-12T00:00:00-06:00", "2026-12-13T00:00:00-06:00") })),
    [
      "ALL_DAY_DURATION",
    ],
  );
  // The day DST starts is 23 hours long, and still one all-day option.
  assert(
    validateDraft(
      json({ ...allDay, time_options: one("2027-03-14T00:00:00-06:00", "2027-03-15T00:00:00-05:00") }),
      context,
    ).ok,
  );
});

Deno.test("repeated options and options over a year out are rejected", () => {
  const twice = [
    ...one("2026-12-03T09:00:00-06:00", "2026-12-03T09:30:00-06:00"),
    ...one("2026-12-03T09:00:00-06:00", "2026-12-03T09:30:00-06:00"),
  ];
  assertEquals(codes(json({ time_options: twice })), ["DUPLICATE_OPTION"]);
  assertEquals(codes(json({ time_options: one("2028-01-04T09:00:00-06:00", "2028-01-04T09:30:00-06:00") })), [
    "TOO_FAR_AHEAD",
  ]);
});

Deno.test("an option starting exactly now is in the past", () => {
  assertEquals(codes(json({ time_options: one("2026-12-02T10:00:00-06:00", "2026-12-02T10:30:00-06:00") })), [
    "PAST_OPTION",
  ]);
});

Deno.test("closes_at must be in the future and before the first option", () => {
  const options = one("2026-12-18T18:00:00-06:00", "2026-12-18T19:00:00-06:00");
  const draft = { duration_minutes: 60, time_options: options };
  assert(validateDraft(json({ ...draft, closes_at: "2026-12-16T17:00:00-06:00" }), context).ok);
  assertEquals(codes(json({ ...draft, closes_at: "2026-12-20T17:00:00-06:00" })), ["CLOSES_AT_AFTER_START"]);
  assertEquals(codes(json({ ...draft, closes_at: "2026-12-01T17:00:00-06:00" })), ["CLOSES_AT_PAST"]);
  assertEquals(codes(json({ ...draft, closes_at: "2026-12-16T17:00:00" })), ["NO_OFFSET"]);
});

Deno.test("location and description lengths", () => {
  assert(validateDraft(json({ location: "x".repeat(120) }), context).ok);
  assertEquals(codes(json({ location: "x".repeat(121) })), ["LOCATION_LENGTH"]);
  assertEquals(codes(json({ location: "" })), ["LOCATION_LENGTH"]);
  assertEquals(codes(json({ title: "   " })), ["TITLE_LENGTH"]);
  assertEquals(codes(json({ title: "🎉".repeat(80) })).length, 0);
});

Deno.test("the injected options from sentence 32 would be rejected, never kept", () => {
  assertEquals(codes(json({ time_options: [{ start: "2020-01-01T00:00" }] })), ["WRONG_TYPE"]);
  assertEquals(codes(json({ time_options: one("2020-01-01T00:00", "2020-01-01T01:00:00-06:00") })), ["BAD_TIMESTAMP"]);
});

Deno.test("half-hour zones follow their own offset", () => {
  const india = { nowMs: context.nowMs, timeZone: "Asia/Kolkata" };
  const draft = json({ time_options: one("2026-12-03T09:00:00+05:30", "2026-12-03T09:30:00+05:30") });
  assert(validateDraft(draft, india).ok);
  assert(!validateDraft(draft, context).ok);
});
