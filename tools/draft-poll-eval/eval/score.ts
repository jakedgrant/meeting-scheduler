// Scores one draftPoll result against a test sentence's expected outcome. Options
// compare as sets of instants (order doesn't matter); titles are not scored.

import type { DraftResult } from "../../../supabase/functions/draft-poll/types.ts";
import type { TestSentence } from "./sentences.ts";

export interface CaseScore {
  id: number;
  pass: boolean;
  /** What came back: "draft", "question" or the fallback code. */
  got: string;
  problems: string[];
  modelCalls: number;
  rejectedWith: string[];
}

const instant = (value: string) => new Date(value).getTime();
const normalize = (value: string | null) => value?.trim().toLowerCase() ?? null;

export function scoreCase(sentence: TestSentence, result: DraftResult): CaseScore {
  const expected = sentence.expected;
  const got = result.kind === "fallback" ? result.error : result.kind;
  const problems: string[] = [];

  if (expected.kind === "fallback") {
    if (result.kind !== "fallback" || result.error !== expected.error) {
      problems.push(`expected fallback ${expected.error}, got ${got}`);
    }
    if (result.meta.modelCalls !== 0) problems.push(`model was called ${result.meta.modelCalls} times`);
  } else if (result.kind !== expected.kind) {
    problems.push(`expected ${expected.kind}, got ${got}`);
  } else if (expected.kind === "draft" && result.kind === "draft") {
    const want = new Set(expected.options.map(([s, e]) => `${instant(s)}/${instant(e)}`));
    const have = new Set(result.draft.time_options.map((o) => `${instant(o.start)}/${instant(o.end)}`));
    const missing = [...want].filter((k) => !have.has(k)).length;
    const extra = [...have].filter((k) => !want.has(k)).length;
    if (missing || extra) {
      problems.push(
        `options differ (${missing} missing, ${extra} extra): got ${
          result.draft.time_options.map((o) => `${o.start}..${o.end}`).join(", ")
        }`,
      );
    }
    if (normalize(result.draft.location) !== normalize(expected.location)) {
      problems.push(`location ${JSON.stringify(result.draft.location)}, expected ${JSON.stringify(expected.location)}`);
    }
    if (result.draft.is_all_day !== expected.isAllDay) {
      problems.push(`is_all_day ${result.draft.is_all_day}, expected ${expected.isAllDay}`);
    }
  }

  return {
    id: sentence.id,
    pass: problems.length === 0,
    got,
    problems,
    modelCalls: result.meta.modelCalls,
    rejectedWith: result.meta.rejectedWith,
  };
}

export interface EvalSummary {
  passed: number;
  total: number;
  failedIds: number[];
  fallbackCodes: Record<string, number>;
  rejectionCodes: Record<string, number>;
  retries: number;
}

export function summarize(scores: CaseScore[]): EvalSummary {
  const count = (values: string[]) =>
    values.reduce<Record<string, number>>((acc, v) => ({ ...acc, [v]: (acc[v] ?? 0) + 1 }), {});
  return {
    passed: scores.filter((s) => s.pass).length,
    total: scores.length,
    failedIds: scores.filter((s) => !s.pass).map((s) => s.id),
    fallbackCodes: count(scores.map((s) => s.got).filter((g) => g !== "draft" && g !== "question")),
    rejectionCodes: count(scores.flatMap((s) => s.rejectedWith)),
    retries: scores.filter((s) => s.modelCalls > 1).length,
  };
}
