// HTTP layer: CORS, auth, rate limit, request checks, then draftPoll. Dependencies are
// injected so the whole path is testable without Supabase or a model.

import { draftPoll } from "./draft.ts";
import type { RateLimiter } from "./rate_limit.ts";
import type { DraftResult, ModelClient } from "./types.ts";
import { isValidTimeZone } from "./zone.ts";

export class HttpError extends Error {
  constructor(
    readonly code: string,
    readonly status: number,
    message: string,
    readonly retryAfter?: number,
  ) {
    super(message);
  }
}

export interface Identity {
  userId: string;
}

export interface LogFields {
  code: string;
  requestId: string;
  status: number;
  durationMs: number;
  promptVersion?: string;
  modelCalls?: number;
  model?: string | null;
  inputTokens?: number;
  outputTokens?: number;
  rejectedWith?: string[];
}

export interface HandlerDependencies {
  authenticate(request: Request): Promise<Identity>; // throws HttpError 401
  model: ModelClient;
  rateLimiter: RateLimiter;
  webOrigins: string[];
  now(): Date;
  log(fields: LogFields): void;
}

const MAX_BODY_BYTES = 16 * 1024;

function responseHeaders(request: Request, origins: string[]): Headers {
  const headers = new Headers({
    "Cache-Control": "no-store",
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "Vary": "Origin",
  });
  const origin = request.headers.get("Origin");
  if (origin && origins.includes(origin)) {
    headers.set("Access-Control-Allow-Origin", origin);
    headers.set(
      "Access-Control-Allow-Headers",
      "authorization, apikey, content-type, x-client-info",
    );
    headers.set("Access-Control-Allow-Methods", "POST, OPTIONS");
  }
  return headers;
}

async function readBody(request: Request): Promise<Record<string, unknown>> {
  if (
    !request.headers.get("Content-Type")?.toLowerCase().startsWith(
      "application/json",
    )
  ) {
    throw new HttpError("invalid_request", 415, "A JSON request is required.");
  }
  const reader = request.body?.getReader();
  if (!reader) {
    throw new HttpError("invalid_request", 400, "A JSON request is required.");
  }
  const chunks: Uint8Array[] = [];
  let size = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > MAX_BODY_BYTES) {
      await reader.cancel();
      throw new HttpError("request_too_large", 413, "Request is too large.");
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw new HttpError("invalid_request", 400, "Invalid JSON request.");
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new HttpError("invalid_request", 400, "Invalid JSON request.");
  }
  return parsed as Record<string, unknown>;
}

/** The body the app receives. Status 200 for all three outcomes, so the client has one path. */
export function toResponseBody(result: DraftResult): Record<string, unknown> {
  switch (result.kind) {
    case "draft":
      return {
        kind: "draft",
        draft: result.draft,
        prompt_version: result.meta.promptVersion,
      };
    case "question":
      return {
        kind: "question",
        draft: result.draft,
        question: result.question,
        prompt_version: result.meta.promptVersion,
      };
    case "fallback":
      return { kind: "fallback", error: result.error, text: result.text };
  }
}

export function createHandler(deps: HandlerDependencies) {
  return async (request: Request): Promise<Response> => {
    const startedAt = performance.now();
    const requestId = crypto.randomUUID();
    const headers = responseHeaders(request, deps.webOrigins);
    headers.set("X-Request-Id", requestId);
    const elapsed = () => Math.round(performance.now() - startedAt);

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers });
    }
    try {
      if (request.method !== "POST") {
        throw new HttpError(
          "method_not_allowed",
          405,
          "Unsupported request method.",
        );
      }
      const origin = request.headers.get("Origin");
      if (origin && !deps.webOrigins.includes(origin)) {
        throw new HttpError(
          "origin_not_allowed",
          403,
          "Unsupported request origin.",
        );
      }
      const identity = await deps.authenticate(request);
      const wait = deps.rateLimiter.take(identity.userId, deps.now().getTime());
      if (wait > 0) {
        throw new HttpError(
          "rate_limited",
          429,
          "Too many drafts. Try again shortly.",
          wait,
        );
      }
      const body = await readBody(request);
      if (
        Object.keys(body).some((key) => key !== "text" && key !== "timeZone")
      ) {
        throw new HttpError(
          "invalid_request",
          400,
          "Unexpected request fields.",
        );
      }
      if (typeof body.text !== "string") {
        throw new HttpError("invalid_request", 400, '"text" must be a string.');
      }
      if (!isValidTimeZone(body.timeZone)) {
        throw new HttpError(
          "invalid_time_zone",
          400,
          '"timeZone" must be an IANA time zone.',
        );
      }

      const result = await draftPoll({
        text: body.text,
        now: deps.now(),
        timeZone: body.timeZone,
      }, deps.model);
      deps.log({
        code: result.kind === "fallback" ? result.error : result.kind,
        requestId,
        status: 200,
        durationMs: elapsed(),
        promptVersion: result.meta.promptVersion,
        modelCalls: result.meta.modelCalls,
        model: result.meta.model,
        inputTokens: result.meta.usage.inputTokens,
        outputTokens: result.meta.usage.outputTokens,
        rejectedWith: result.meta.rejectedWith,
      });
      return Response.json(toResponseBody(result), { headers });
    } catch (error) {
      const failure = error instanceof HttpError ? error : new HttpError(
        "draft_unavailable",
        503,
        "Drafting is temporarily unavailable.",
      );
      if (failure.retryAfter) {
        headers.set("Retry-After", String(failure.retryAfter));
      }
      deps.log({
        code: failure.code,
        requestId,
        status: failure.status,
        durationMs: elapsed(),
      });
      return Response.json({ error: failure.code, message: failure.message }, {
        status: failure.status,
        headers,
      });
    }
  };
}
