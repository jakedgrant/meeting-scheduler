import { assert, assertEquals } from "jsr:@std/assert@1.0.13";
import {
  createHandler,
  type HandlerDependencies,
  HttpError,
  type LogFields,
} from "../../../supabase/functions/draft-poll/handler.ts";
import { RateLimiter } from "../../../supabase/functions/draft-poll/rate_limit.ts";
import { EVAL_NOW } from "../eval/sentences.ts";
import { fixture, ScriptedModel } from "./fake_model.ts";

const ORIGIN = "https://app.meetful.example";
const SENTENCE = "Coffee with Sam tomorrow at 9, 30 minutes";

function setup(model = new ScriptedModel({ text: fixture("valid_sentence_2.txt") }), limit = 20) {
  const logs: LogFields[] = [];
  const deps: HandlerDependencies = {
    authenticate: (request) => {
      if (request.headers.get("Authorization") !== "Bearer good-token") {
        return Promise.reject(new HttpError("unauthorized", 401, "Sign in to continue."));
      }
      return Promise.resolve({ userId: "0b5c4a8e-2f31-4c1e-9d7a-5a2f6c1d9e10" });
    },
    model,
    rateLimiter: new RateLimiter(limit),
    webOrigins: [ORIGIN],
    now: () => EVAL_NOW,
    log: (fields) => logs.push(fields),
  };
  return { handler: createHandler(deps), logs, model };
}

function post(body: unknown, headers: Record<string, string> = {}) {
  return new Request("https://example.supabase.co/functions/v1/draft-poll", {
    method: "POST",
    headers: { "Authorization": "Bearer good-token", "Content-Type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}
const goodBody = { text: SENTENCE, timeZone: "America/Chicago" };

Deno.test("a signed-in request gets the draft and a log line without the sentence", async () => {
  const { handler, logs } = setup();
  const response = await handler(post(goodBody));
  assertEquals(response.status, 200);
  assertEquals(response.headers.get("Cache-Control"), "no-store");
  const body = await response.json();
  assertEquals(body.kind, "draft");
  assertEquals(body.draft.title, "Coffee with Sam");
  assertEquals(body.prompt_version, "draft-poll-2026-12-01.1");
  assertEquals(logs.length, 1);
  assertEquals(logs[0].code, "draft");
  assertEquals(logs[0].modelCalls, 1);
  const logged = JSON.stringify(logs);
  assert(!logged.includes("Sam") && !logged.includes("Coffee"), logged);
});

Deno.test("a fallback still answers 200, with the text for the empty form", async () => {
  const { handler } = setup(new ScriptedModel({ refusal: true }));
  const response = await handler(post(goodBody));
  assertEquals(response.status, 200);
  assertEquals(await response.json(), { kind: "fallback", error: "MODEL_REFUSED", text: SENTENCE });
});

Deno.test("input rejected before the model never reaches it", async () => {
  const { handler, model } = setup();
  const response = await handler(post({ text: "   ", timeZone: "America/Chicago" }));
  assertEquals((await response.json()).error, "EMPTY_INPUT");
  assertEquals(model.calls, 0);
});

Deno.test("no or bad sign-in is 401 and the model is not called", async () => {
  const { handler, model } = setup();
  for (const auth of [undefined, "Bearer bad"]) {
    const request = post(goodBody, auth ? { Authorization: auth } : {});
    if (!auth) request.headers.delete("Authorization");
    const response = await handler(request);
    assertEquals(response.status, 401);
    assertEquals((await response.json()).error, "unauthorized");
  }
  assertEquals(model.calls, 0);
});

Deno.test("request checks: method, content type, size, JSON, fields and time zone", async () => {
  const { handler, model } = setup();
  const cases: Array<[Request, number, string]> = [
    [new Request("https://x/draft-poll", { method: "GET" }), 405, "method_not_allowed"],
    [post(goodBody, { "Content-Type": "text/plain" }), 415, "invalid_request"],
    [post({ text: "x".repeat(17_000), timeZone: "America/Chicago" }), 413, "request_too_large"],
    [post("{not json"), 400, "invalid_request"],
    [post([goodBody]), 400, "invalid_request"],
    [post({ ...goodBody, userId: "someone-else" }), 400, "invalid_request"],
    [post({ text: 42, timeZone: "America/Chicago" }), 400, "invalid_request"],
    [post({ text: SENTENCE }), 400, "invalid_time_zone"],
    [post({ text: SENTENCE, timeZone: "Mars/Olympus_Mons" }), 400, "invalid_time_zone"],
  ];
  for (const [request, status, error] of cases) {
    const response = await handler(request);
    assertEquals(response.status, status, error);
    assertEquals((await response.json()).error, error);
  }
  assertEquals(model.calls, 0);
});

Deno.test("CORS: allowed origin gets headers, others are refused", async () => {
  const { handler, model } = setup();
  const preflight = await handler(
    new Request("https://x/draft-poll", { method: "OPTIONS", headers: { Origin: ORIGIN } }),
  );
  assertEquals(preflight.status, 204);
  assertEquals(preflight.headers.get("Access-Control-Allow-Origin"), ORIGIN);
  const other = await handler(post(goodBody, { Origin: "https://evil.example" }));
  assertEquals(other.status, 403);
  assertEquals(other.headers.get("Access-Control-Allow-Origin"), null);
  assertEquals(model.calls, 0);
  // The iOS app sends no Origin header and is allowed through.
  const app = await handler(post(goodBody));
  assertEquals(app.status, 200);
});

Deno.test("the per-user limit answers 429 with Retry-After", async () => {
  const valid = { text: fixture("valid_sentence_2.txt") };
  const { handler, model } = setup(new ScriptedModel(valid, valid, valid), 2);
  assertEquals((await handler(post(goodBody))).status, 200);
  assertEquals((await handler(post(goodBody))).status, 200);
  const limited = await handler(post(goodBody));
  assertEquals(limited.status, 429);
  assertEquals((await limited.json()).error, "rate_limited");
  assertEquals(limited.headers.get("Retry-After"), "600");
  assertEquals(model.calls, 2);
});

Deno.test("an unexpected error becomes 503 without details", async () => {
  const { handler } = setup();
  const broken = createHandler({
    authenticate: () => Promise.reject(new Error("database password in this message")),
    model: new ScriptedModel(),
    rateLimiter: new RateLimiter(),
    webOrigins: [],
    now: () => EVAL_NOW,
    log: () => {},
  });
  const response = await broken(post(goodBody));
  assertEquals(response.status, 503);
  const text = await response.text();
  assert(!text.includes("password"));
  assertEquals((await handler(post(goodBody))).status, 200);
});

Deno.test("RateLimiter: the window slides and old users are evicted", () => {
  const limiter = new RateLimiter(2, 60_000, 2);
  assertEquals(limiter.take("a", 0), 0);
  assertEquals(limiter.take("a", 1_000), 0);
  assertEquals(limiter.take("a", 2_000), 58);
  assertEquals(limiter.take("a", 60_001), 0);
  limiter.take("b", 60_002);
  limiter.take("c", 60_003); // evicts "a", the least recently used
  assertEquals(limiter.take("a", 60_004), 0);
});
