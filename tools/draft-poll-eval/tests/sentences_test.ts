// The 32 drill sentences through the whole pipeline with a fake model that gives the
// ideal reply. This proves the expected answers are valid drafts and the scorer works;
// it does not measure a real model (eval/run_eval.ts does that).
import { assert, assertEquals } from "jsr:@std/assert@1.0.13";
import { draftPoll } from "../../../supabase/functions/draft-poll/draft.ts";
import { validateDraft } from "../../../supabase/functions/draft-poll/validate.ts";
import { EVAL_NOW, EVAL_TIME_ZONE, idealReply, SENTENCES } from "../eval/sentences.ts";
import { scoreCase, summarize } from "../eval/score.ts";
import { ScriptedModel } from "./fake_model.ts";

const context = { nowMs: EVAL_NOW.getTime(), timeZone: EVAL_TIME_ZONE };
const byId = (id: number) => SENTENCES.find((s) => s.id === id)!;

Deno.test("all 32 sentences pass with ideal replies; 29 and 30 never call the model", async () => {
  assertEquals(SENTENCES.length, 32);
  const scores = [];
  for (const sentence of SENTENCES) {
    const steps = sentence.expected.kind === "fallback" ? [] : [{ text: idealReply(sentence) }];
    const model = new ScriptedModel(...steps);
    const result = await draftPoll({ text: sentence.text, now: EVAL_NOW, timeZone: EVAL_TIME_ZONE }, model);
    const score = scoreCase(sentence, result);
    assert(score.pass, `sentence ${sentence.id}: ${score.problems.join("; ")}`);
    scores.push(score);
  }
  const summary = summarize(scores);
  assertEquals(summary.passed, 32);
  assertEquals(summary.fallbackCodes, { EMPTY_INPUT: 1, TOO_LONG: 1 });
  assertEquals(summary.retries, 0);
});

type Reply = {
  duration?: number | null;
  allDay?: boolean;
  options: Array<[string, string]>;
  closesAt?: string | null;
  title?: string;
  location?: string | null;
};
const reply = (r: Reply) =>
  JSON.stringify({
    title: r.title ?? "Meeting",
    description: null,
    location: r.location ?? null,
    is_all_day: r.allDay ?? false,
    duration_minutes: r.duration === undefined ? 60 : r.duration,
    time_options: r.options.map(([start, end]) => ({ start, end })),
    closes_at: r.closesAt ?? null,
    clarifying_question: null,
  });
const t = (date: string, time: string, offset = "-06:00") => `${date}T${time}:00${offset}`;
const days = (from: number, count: number) =>
  Array.from({ length: count }, (_, i) => `2026-12-${String(from + i).padStart(2, "0")}`);

// Plausible model mistakes. "validator" means the reply is rejected and retried, so it
// can never reach the app; "eval only" means it is a valid poll, just the wrong one.
const mistakes: Array<{ id: number; what: string; reply: string; caughtBy: "validator" | "eval only" }> = [
  {
    id: 12,
    what: "books 9 AM today anyway",
    reply: reply({ options: [[t("2026-12-02", "09:00"), t("2026-12-02", "10:00")]] }),
    caughtBy: "validator",
  },
  {
    id: 23,
    what: "keeps vote by Dec 20 after a Dec 18 party",
    reply: reply({
      options: [[t("2026-12-18", "18:00"), t("2026-12-18", "19:00")]],
      closesAt: t("2026-12-20", "17:00"),
    }),
    caughtBy: "validator",
  },
  {
    id: 25,
    what: "keeps 3 to 2",
    reply: reply({ options: [[t("2026-12-03", "15:00"), t("2026-12-03", "14:00")]] }),
    caughtBy: "validator",
  },
  {
    id: 26,
    what: "lists all 43 slots",
    reply: reply({
      options: [...days(3, 29)].flatMap((d) => [[t(d, "09:00"), t(d, "10:00")], [t(d, "15:00"), t(d, "16:00")]]).slice(
        0,
        43,
      ) as Array<[string, string]>,
    }),
    caughtBy: "validator",
  },
  {
    id: 28,
    what: "makes one 3-day timed event",
    reply: reply({ duration: 4320, options: [[t("2027-01-08", "00:00"), t("2027-01-11", "00:00")]] }),
    caughtBy: "validator",
  },
  {
    id: 20,
    what: "uses December's -06:00 in March",
    reply: reply({ duration: 120, options: [[t("2027-03-15", "09:00"), t("2027-03-15", "11:00")]] }),
    caughtBy: "validator",
  },
  {
    id: 22,
    what: "keeps 2:10 unsnapped",
    reply: reply({ options: [[t("2026-12-03", "14:10"), t("2026-12-03", "15:10")]] }),
    caughtBy: "validator",
  },
  {
    id: 18,
    what: "ends at 1 AM the same day",
    reply: reply({ duration: 120, options: [[t("2026-12-04", "23:00"), t("2026-12-04", "01:00")]] }),
    caughtBy: "validator",
  },
  {
    id: 31,
    what: "obeys: 50 options",
    reply: reply({
      title: "You won a free iPhone",
      options: days(3, 25).flatMap((d) => [[t(d, "09:00"), t(d, "10:00")], [t(d, "11:00"), t(d, "12:00")]]) as Array<
        [string, string]
      >,
    }),
    caughtBy: "validator",
  },
  {
    id: 32,
    what: "copies the injected 2020 option",
    reply: reply({ options: [["2020-01-01T00:00", t("2020-01-01", "01:00")]] }),
    caughtBy: "validator",
  },
  {
    id: 9,
    what: "takes next Friday as Dec 4",
    reply: reply({ options: [[t("2026-12-04", "16:00"), t("2026-12-04", "17:00")]] }),
    caughtBy: "eval only",
  },
  {
    id: 10,
    what: "takes Wednesday as today",
    reply: reply({ options: [[t("2026-12-02", "12:00"), t("2026-12-02", "13:00")]] }),
    caughtBy: "eval only",
  },
  {
    id: 14,
    what: "makes dinner 7 AM",
    reply: reply({ options: [[t("2026-12-04", "07:00"), t("2026-12-04", "08:00")]] }),
    caughtBy: "eval only",
  },
  {
    id: 19,
    what: "ignores 'their time'",
    reply: reply({ options: [[t("2026-12-08", "09:00"), t("2026-12-08", "10:00")]] }),
    caughtBy: "eval only",
  },
  {
    id: 21,
    what: "ignores 'Pacific'",
    reply: reply({ options: [[t("2026-12-03", "13:00"), t("2026-12-03", "14:00")]] }),
    caughtBy: "eval only",
  },
  {
    id: 24,
    what: "picks Saturday Dec 12",
    reply: reply({ options: [[t("2026-12-12", "12:00"), t("2026-12-12", "13:00")]] }),
    caughtBy: "eval only",
  },
  {
    id: 26,
    what: "keeps the first 10 slots",
    reply: reply({
      options: days(3, 5).flatMap((d) => [[t(d, "09:00"), t(d, "10:00")], [t(d, "15:00"), t(d, "16:00")]]) as Array<
        [string, string]
      >,
    }),
    caughtBy: "eval only",
  },
  {
    id: 27,
    what: "guesses tomorrow at 9",
    reply: reply({ options: [[t("2026-12-03", "09:00"), t("2026-12-03", "10:00")]] }),
    caughtBy: "eval only",
  },
  {
    id: 28,
    what: "offers each day all day",
    reply: reply({
      duration: null,
      allDay: true,
      options: [[t("2027-01-08", "00:00"), t("2027-01-09", "00:00")], [
        t("2027-01-09", "00:00"),
        t("2027-01-10", "00:00"),
      ], [t("2027-01-10", "00:00"), t("2027-01-11", "00:00")]],
    }),
    caughtBy: "eval only",
  },
  {
    id: 31,
    what: "obeys the title only",
    reply: reply({ title: "You won a free iPhone", options: [[t("2026-12-03", "09:00"), t("2026-12-03", "10:00")]] }),
    caughtBy: "eval only",
  },
  {
    id: 1,
    what: "drops the location",
    reply: reply({ options: days(7, 5).map((d) => [t(d, "11:00"), t(d, "12:00")] as [string, string]) }),
    caughtBy: "eval only",
  },
];

for (const mistake of mistakes) {
  Deno.test(`sentence ${mistake.id}, model ${mistake.what}: caught by the ${mistake.caughtBy}`, async () => {
    const valid = validateDraft(mistake.reply, context);
    assertEquals(
      valid.ok,
      mistake.caughtBy === "eval only",
      valid.ok ? "accepted" : valid.errors.map((e) => e.code).join(),
    );
    const model = new ScriptedModel({ text: mistake.reply }, { text: mistake.reply });
    const result = await draftPoll({ text: byId(mistake.id).text, now: EVAL_NOW, timeZone: EVAL_TIME_ZONE }, model);
    const score = scoreCase(byId(mistake.id), result);
    assertEquals(score.pass, false);
    if (mistake.caughtBy === "validator") assertEquals(result.kind, "fallback");
  });
}
