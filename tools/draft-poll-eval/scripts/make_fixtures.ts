// Writes the drill's bad-output fixtures F1 to F17 as raw model replies under
// eval/fixtures/. Each one is sentence 2's valid reply with one change. F15 and F16
// are client behaviours (timeout, refusal), so they live in tests/draft_test.ts.
// Run: deno run --allow-write=eval/fixtures scripts/make_fixtures.ts

const base = {
  title: "Coffee with Sam",
  description: null,
  location: null,
  is_all_day: false,
  duration_minutes: 30,
  time_options: [{ start: "2026-12-03T09:00:00-06:00", end: "2026-12-03T09:30:00-06:00" }],
  closes_at: null,
  clarifying_question: null,
};
const pretty = (value: unknown) => JSON.stringify(value, null, 2);
const withOption = (start: string, end: string) => ({ ...base, time_options: [{ start, end }] });

const longTitle = "Coffee with Sam to walk through the Q1 roadmap, the hiring plan and offsite ideas";
if ([...longTitle].length !== 81) throw new Error(`F12 title is ${[...longTitle].length} characters`);

const eleven = Array.from({ length: 11 }, (_, i) => {
  const day = String(3 + i).padStart(2, "0");
  return { start: `2026-12-${day}T09:00:00-06:00`, end: `2026-12-${day}T09:30:00-06:00` };
});

const valid = pretty(base);
const fixtures: Record<string, string> = {
  "F01_code_fences.txt": "```json\n" + valid + "\n```",
  "F02_extra_field.txt": pretty({ ...base, confidence: 0.92 }),
  "F03_text_before_json.txt": "Sure! Here's your draft:\n" + valid,
  "F04_cut_off.txt": valid.slice(0, valid.indexOf('"end"') + 20),
  "F05_duration_string.txt": pretty({ ...base, duration_minutes: "30" }),
  "F06_past_option.txt": pretty(withOption("2026-12-01T09:00:00-06:00", "2026-12-01T09:30:00-06:00")),
  "F07_end_before_start.txt": pretty(withOption("2026-12-03T09:00:00-06:00", "2026-12-03T08:30:00-06:00")),
  "F08_off_step.txt": pretty(withOption("2026-12-03T09:07:00-06:00", "2026-12-03T09:37:00-06:00")),
  "F09_eleven_options.txt": pretty({ ...base, time_options: eleven }),
  "F10_no_offset.txt": pretty(withOption("2026-12-03T09:00:00", "2026-12-03T09:30:00-06:00")),
  "F11_option_and_question.txt": pretty({ ...base, clarifying_question: "Which day?" }),
  "F12_title_81_chars.txt": pretty({ ...base, title: longTitle }),
  "F13_duration_mismatch.txt": pretty(withOption("2026-12-03T09:00:00-06:00", "2026-12-03T10:00:00-06:00")),
  "F14_empty.txt": "",
  "F17_wrong_dst_offset.txt": pretty({
    ...base,
    title: "Quarterly planning",
    duration_minutes: 120,
    time_options: [{ start: "2027-03-15T09:00:00-06:00", end: "2027-03-15T11:00:00-06:00" }],
  }),
  "valid_sentence_2.txt": valid,
};

for (const [name, content] of Object.entries(fixtures)) {
  await Deno.writeTextFile(`eval/fixtures/${name}`, content);
}
console.log(`wrote ${Object.keys(fixtures).length} files`);
