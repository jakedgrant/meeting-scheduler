// The orchestrator: input checks, one model call, strict validation, one retry with
// the errors, and a fallback that keeps the user's text so the empty form can open.

import { buildUserMessage, PROMPT_VERSION, SYSTEM_PROMPT } from "./prompt.ts";
import {
  type DraftResult,
  type FallbackCode,
  LIMITS,
  type ModelClient,
  ModelTimeoutError,
  type ResultMeta,
  type ValidationCode,
} from "./types.ts";
import { validateDraft } from "./validate.ts";

export interface DraftInput {
  text: string;
  now: Date;
  timeZone: string; // already checked with isValidTimeZone
}

const MAX_ATTEMPTS = 2;

export async function draftPoll(
  input: DraftInput,
  model: ModelClient,
): Promise<DraftResult> {
  const meta: ResultMeta = {
    promptVersion: PROMPT_VERSION,
    modelCalls: 0,
    model: null,
    usage: { inputTokens: 0, outputTokens: 0 },
    rejectedWith: [],
  };
  const fallback = (error: FallbackCode): DraftResult => ({
    kind: "fallback",
    error,
    text: input.text,
    meta,
  });

  const sentence = input.text.trim();
  if (sentence.length === 0) return fallback("EMPTY_INPUT");
  if ([...sentence].length > LIMITS.inputMaxChars) return fallback("TOO_LONG");

  const nowMs = input.now.getTime();
  let retryErrors: string[] = [];
  let lastFailure: FallbackCode = "INVALID_OUTPUT";

  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
    meta.modelCalls++;
    let reply;
    try {
      reply = await model.complete({
        system: SYSTEM_PROMPT,
        user: buildUserMessage(sentence, nowMs, input.timeZone, retryErrors),
      });
    } catch (error) {
      if (error instanceof ModelTimeoutError) {
        lastFailure = "MODEL_TIMEOUT";
        retryErrors = [];
        continue;
      }
      return fallback("MODEL_UNAVAILABLE");
    }
    meta.model = reply.model ?? meta.model;
    meta.usage.inputTokens += reply.usage.inputTokens;
    meta.usage.outputTokens += reply.usage.outputTokens;

    if (reply.type === "refusal") return fallback("MODEL_REFUSED");

    let codes: ValidationCode[];
    let messages: string[];
    if (reply.stopReason === "max_tokens") {
      codes = ["TRUNCATED"];
      messages = [
        "The reply was cut off. Reply with one short, complete JSON object.",
      ];
    } else {
      const result = validateDraft(reply.text, {
        nowMs,
        timeZone: input.timeZone,
      });
      if (result.ok) {
        const draft = result.draft;
        return draft.clarifying_question === null
          ? { kind: "draft", draft, meta }
          : {
            kind: "question",
            draft,
            question: draft.clarifying_question,
            meta,
          };
      }
      codes = result.errors.map((e) => e.code);
      messages = [
        ...new Set(result.errors.map((e) => `${e.code}: ${e.message}`)),
      ].slice(0, 10);
    }
    meta.rejectedWith.push(...codes);
    lastFailure = "INVALID_OUTPUT";
    retryErrors = messages;
  }
  return fallback(lastFailure);
}
