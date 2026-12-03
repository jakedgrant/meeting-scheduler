// The draft contract from the "Describe your meeting" plan. The edge function returns
// it; the app maps it onto its existing create form and saves through create_poll.

export interface TimeOption {
  start: string; // ISO 8601 with the organizer's offset for that date
  end: string;
}

export interface Draft {
  title: string;
  description: string | null;
  location: string | null;
  is_all_day: boolean;
  duration_minutes: number | null;
  time_options: TimeOption[];
  closes_at: string | null;
  clarifying_question: string | null;
}

export const DRAFT_FIELDS = [
  "title",
  "description",
  "location",
  "is_all_day",
  "duration_minutes",
  "time_options",
  "closes_at",
  "clarifying_question",
] as const;

export const LIMITS = {
  inputMaxChars: 500,
  titleMaxChars: 80,
  locationMaxChars: 120,
  descriptionMaxChars: 500,
  questionMaxChars: 200,
  maxOptions: 10,
  stepMinutes: 15,
  minDurationMinutes: 15,
  maxDurationMinutes: 480,
  horizonDays: 366,
} as const;

export type ValidationCode =
  | "EMPTY_OUTPUT"
  | "NOT_JSON"
  | "PARSE_ERROR"
  | "TRUNCATED"
  | "NOT_OBJECT"
  | "MISSING_FIELD"
  | "WRONG_TYPE"
  | "TITLE_LENGTH"
  | "LOCATION_LENGTH"
  | "DESCRIPTION_LENGTH"
  | "QUESTION_LENGTH"
  | "BOTH_SET"
  | "NEITHER_SET"
  | "TOO_MANY_OPTIONS"
  | "BAD_TIMESTAMP"
  | "NO_OFFSET"
  | "WRONG_OFFSET"
  | "OFF_STEP"
  | "ENDS_BEFORE_START"
  | "DURATION_MISMATCH"
  | "DURATION_RANGE"
  | "ALL_DAY_SHAPE"
  | "ALL_DAY_DURATION"
  | "PAST_OPTION"
  | "TOO_FAR_AHEAD"
  | "DUPLICATE_OPTION"
  | "CLOSES_AT_PAST"
  | "CLOSES_AT_AFTER_START";

export interface ValidationError {
  code: ValidationCode;
  message: string; // fed back to the model on the retry; never contains the user's text
}

export type FallbackCode =
  | "EMPTY_INPUT"
  | "TOO_LONG"
  | "INVALID_OUTPUT"
  | "MODEL_TIMEOUT"
  | "MODEL_REFUSED"
  | "MODEL_UNAVAILABLE";

export interface Usage {
  inputTokens: number;
  outputTokens: number;
}

export interface ResultMeta {
  promptVersion: string;
  modelCalls: number;
  model: string | null;
  usage: Usage;
  /** Validation codes from every rejected attempt, for logs and evals. */
  rejectedWith: ValidationCode[];
}

export type DraftResult =
  | { kind: "draft"; draft: Draft; meta: ResultMeta }
  | { kind: "question"; draft: Draft; question: string; meta: ResultMeta }
  | { kind: "fallback"; error: FallbackCode; text: string; meta: ResultMeta };

/** What the model is asked. `system` is stable across requests; `user` carries the date context and the sentence. */
export interface ModelRequest {
  system: string;
  user: string;
}

export type ModelReply =
  | {
    type: "text";
    text: string;
    stopReason: string | null;
    model: string | null;
    usage: Usage;
  }
  | {
    type: "refusal";
    category: string | null;
    model: string | null;
    usage: Usage;
  };

/** The model sits behind this interface, so tests and evals can swap in a fake. */
export interface ModelClient {
  complete(request: ModelRequest): Promise<ModelReply>;
}

/** The call ran past its time budget. Retried once. */
export class ModelTimeoutError extends Error {
  constructor() {
    super("Model call timed out");
    this.name = "ModelTimeoutError";
  }
}

/** Rate limit, overload, auth or network failure. Not retried here; the form opens empty. */
export class ModelUnavailableError extends Error {
  constructor(readonly status: number | null = null) {
    super("Model is unavailable");
    this.name = "ModelUnavailableError";
  }
}
