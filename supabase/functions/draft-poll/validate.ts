// Strict check of the model's reply. It never guesses: the only repairs are stripping
// a code fence around the whole reply and dropping fields it doesn't know. Anything
// else is a rejection, and the reasons go back to the model on the one retry.

import {
  type Draft,
  DRAFT_FIELDS,
  LIMITS,
  type TimeOption,
  type ValidationCode,
  type ValidationError,
} from "./types.ts";
import {
  formatOffset,
  localDateTime,
  offsetMinutesAt,
  parseTimestamp,
} from "./zone.ts";

export interface ValidationContext {
  nowMs: number;
  timeZone: string;
  maxOptions?: number;
}

export type ValidationResult =
  | { ok: true; draft: Draft }
  | { ok: false; errors: ValidationError[] };

const MINUTE = 60_000;
const DAY = 24 * 60 * MINUTE;
const FENCE = /^```(?:json|JSON)?[ \t]*\r?\n([\s\S]*?)\r?\n?```$/;

export function validateDraft(
  raw: string,
  context: ValidationContext,
): ValidationResult {
  const errors: ValidationError[] = [];
  const fail = (code: ValidationCode, message: string) => {
    errors.push({ code, message });
  };

  let text = raw.trim();
  const fenced = FENCE.exec(text);
  if (fenced) text = fenced[1].trim();
  if (text === "") {
    fail("EMPTY_OUTPUT", "The reply was empty. Reply with one JSON object.");
    return { ok: false, errors };
  }
  if (!text.startsWith("{")) {
    fail(
      "NOT_JSON",
      "The reply must be only a JSON object, with no text before or after it.",
    );
    return { ok: false, errors };
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    fail(
      "PARSE_ERROR",
      "The reply is not valid JSON (it may be cut off). Reply with one complete JSON object.",
    );
    return { ok: false, errors };
  }
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
    fail("NOT_OBJECT", "The reply must be a JSON object.");
    return { ok: false, errors };
  }
  const input = parsed as Record<string, unknown>;

  for (const field of DRAFT_FIELDS) {
    if (!(field in input)) {
      fail(
        "MISSING_FIELD",
        `Field "${field}" is missing; use null where the field allows it.`,
      );
    }
  }
  if (errors.length) return { ok: false, errors };

  const title = input.title;
  if (typeof title !== "string") {
    fail("WRONG_TYPE", `"title" must be a string.`);
  } else if (
    title.trim().length === 0 || [...title].length > LIMITS.titleMaxChars
  ) {
    fail(
      "TITLE_LENGTH",
      `"title" must be 1 to ${LIMITS.titleMaxChars} characters.`,
    );
  }

  checkOptionalText(
    input.description,
    "description",
    LIMITS.descriptionMaxChars,
    "DESCRIPTION_LENGTH",
    fail,
  );
  checkOptionalText(
    input.location,
    "location",
    LIMITS.locationMaxChars,
    "LOCATION_LENGTH",
    fail,
  );
  checkOptionalText(
    input.clarifying_question,
    "clarifying_question",
    LIMITS.questionMaxChars,
    "QUESTION_LENGTH",
    fail,
  );

  const isAllDay = input.is_all_day;
  if (typeof isAllDay !== "boolean") {
    fail("WRONG_TYPE", `"is_all_day" must be true or false.`);
  }

  const duration = input.duration_minutes;
  if (
    duration !== null &&
    (typeof duration !== "number" || !Number.isInteger(duration))
  ) {
    fail("WRONG_TYPE", `"duration_minutes" must be a whole number or null.`);
  }

  const rawOptions = input.time_options;
  if (!Array.isArray(rawOptions)) {
    fail("WRONG_TYPE", `"time_options" must be an array.`);
  }
  if (input.closes_at !== null && typeof input.closes_at !== "string") {
    fail("WRONG_TYPE", `"closes_at" must be a date-time string or null.`);
  }
  if (errors.length) return { ok: false, errors };

  const options = rawOptions as unknown[];
  const question = input.clarifying_question as string | null;
  const maxOptions = context.maxOptions ?? LIMITS.maxOptions;

  if (options.length > 0 && question !== null) {
    fail(
      "BOTH_SET",
      "Set either time_options or clarifying_question, not both. When asking a question, time_options must be [].",
    );
  }
  if (options.length === 0 && question === null) {
    fail(
      "NEITHER_SET",
      "Give at least one time option, or ask one clarifying question.",
    );
  }
  if (options.length > maxOptions) {
    fail(
      "TOO_MANY_OPTIONS",
      `At most ${maxOptions} time options are allowed; ask a question instead of listing more.`,
    );
  }

  if (isAllDay === true && duration !== null) {
    fail(
      "ALL_DAY_DURATION",
      `All-day drafts must have "duration_minutes": null.`,
    );
  }
  if (
    isAllDay === false && typeof duration === "number" &&
    (duration < LIMITS.minDurationMinutes ||
      duration > LIMITS.maxDurationMinutes)
  ) {
    fail(
      "DURATION_RANGE",
      `"duration_minutes" must be ${LIMITS.minDurationMinutes} to ${LIMITS.maxDurationMinutes}.`,
    );
  }
  if (isAllDay === false && duration === null && options.length > 0) {
    fail(
      "WRONG_TYPE",
      `"duration_minutes" is required when there are time options.`,
    );
  }

  const timeOptions: TimeOption[] = [];
  const seen = new Set<string>();
  let earliestStart = Infinity;
  options.forEach((option, index) => {
    const label = `time_options[${index}]`;
    if (
      option === null || typeof option !== "object" || Array.isArray(option)
    ) {
      fail("WRONG_TYPE", `${label} must be an object with "start" and "end".`);
      return;
    }
    const { start, end } = option as Record<string, unknown>;
    if (typeof start !== "string" || typeof end !== "string") {
      fail("WRONG_TYPE", `${label} needs "start" and "end" strings.`);
      return;
    }
    const startTime = checkTimestamp(start, `${label}.start`, context, fail);
    const endTime = checkTimestamp(end, `${label}.end`, context, fail);
    timeOptions.push({ start, end }); // unknown keys inside an option are dropped
    if (startTime === null || endTime === null) return;

    const key = `${startTime}/${endTime}`;
    if (seen.has(key)) {
      fail("DUPLICATE_OPTION", `${label} repeats an earlier option.`);
    }
    seen.add(key);
    earliestStart = Math.min(earliestStart, startTime);

    if (endTime <= startTime) {
      fail("ENDS_BEFORE_START", `${label} ends before it starts.`);
    }
    if (startTime <= context.nowMs) {
      fail(
        "PAST_OPTION",
        `${label} starts in the past; every option must be after now.`,
      );
    }
    if (startTime > context.nowMs + LIMITS.horizonDays * DAY) {
      fail("TOO_FAR_AHEAD", `${label} is more than a year away.`);
    }

    if (isAllDay === true) {
      const startLocal = localDateTime(startTime, context.timeZone);
      const endLocal = localDateTime(endTime, context.timeZone);
      const nextDay = new Date(
        Date.UTC(startLocal.year, startLocal.month - 1, startLocal.day + 1),
      );
      const midnight = (t: typeof startLocal) =>
        t.hour === 0 && t.minute === 0 && t.second === 0;
      if (
        !midnight(startLocal) || !midnight(endLocal) ||
        endLocal.year !== nextDay.getUTCFullYear() ||
        endLocal.month !== nextDay.getUTCMonth() + 1 ||
        endLocal.day !== nextDay.getUTCDate()
      ) {
        fail(
          "ALL_DAY_SHAPE",
          `${label} must run from local midnight to the next local midnight.`,
        );
      }
    } else if (
      isAllDay === false && typeof duration === "number" && endTime > startTime
    ) {
      const minutes = (endTime - startTime) / MINUTE;
      if (minutes !== duration) {
        fail(
          "DURATION_MISMATCH",
          `${label} lasts ${minutes} minutes but "duration_minutes" is ${duration}.`,
        );
      }
    }
  });

  if (typeof input.closes_at === "string") {
    const closes = checkTimestamp(
      input.closes_at,
      "closes_at",
      context,
      fail,
      false,
    );
    if (closes !== null) {
      if (closes <= context.nowMs) {
        fail("CLOSES_AT_PAST", `"closes_at" must be in the future.`);
      }
      if (Number.isFinite(earliestStart) && closes >= earliestStart) {
        fail(
          "CLOSES_AT_AFTER_START",
          `"closes_at" must be before the first time option.`,
        );
      }
    }
  }

  if (errors.length) return { ok: false, errors };
  return {
    ok: true,
    draft: {
      title: title as string,
      description: input.description as string | null,
      location: input.location as string | null,
      is_all_day: isAllDay as boolean,
      duration_minutes: duration as number | null,
      time_options: timeOptions,
      closes_at: input.closes_at as string | null,
      clarifying_question: question,
    },
  };
}

function checkOptionalText(
  value: unknown,
  field: string,
  maxChars: number,
  code: ValidationCode,
  fail: (code: ValidationCode, message: string) => void,
) {
  if (value === null) return;
  if (typeof value !== "string") {
    fail("WRONG_TYPE", `"${field}" must be a string or null.`);
  } else if (value.trim().length === 0 || [...value].length > maxChars) {
    fail(code, `"${field}" must be null or 1 to ${maxChars} characters.`);
  }
}

/** Returns the instant, or null after recording why the timestamp is rejected. */
function checkTimestamp(
  value: string,
  label: string,
  context: ValidationContext,
  fail: (code: ValidationCode, message: string) => void,
  onStep = true,
): number | null {
  const parsed = parseTimestamp(value);
  if (parsed === null) {
    fail("BAD_TIMESTAMP", `${label} must look like 2026-12-03T09:00:00-06:00.`);
    return null;
  }
  if (!parsed.hasOffset) {
    fail(
      "NO_OFFSET",
      `${label} has no UTC offset; add the organizer's offset for that date.`,
    );
    return null;
  }
  const expected = offsetMinutesAt(parsed.instantMs, context.timeZone);
  if (parsed.offsetMinutes !== expected) {
    fail(
      "WRONG_OFFSET",
      `${label} uses offset ${
        formatOffset(parsed.offsetMinutes)
      }, but ${context.timeZone} is ${formatOffset(expected)} at that time.`,
    );
    return null;
  }
  if (
    onStep && (parsed.minute % LIMITS.stepMinutes !== 0 || parsed.second !== 0)
  ) {
    fail("OFF_STEP", `${label} must fall on :00, :15, :30 or :45.`);
  }
  return parsed.instantMs;
}
