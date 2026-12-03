// Checks the SDK request shape and error mapping with a fake fetch. Nothing leaves
// the machine: tests run without network permission.
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1.0.13";
import Anthropic from "npm:@anthropic-ai/sdk@1.14.0";
import { AnthropicModelClient, DEFAULT_MODEL_OPTIONS } from "../../../supabase/functions/draft-poll/anthropic.ts";
import { ModelTimeoutError, ModelUnavailableError } from "../../../supabase/functions/draft-poll/types.ts";

const request = { system: "SYSTEM", user: "USER" };

function clientWith(fetchImpl: typeof fetch, timeoutMs = DEFAULT_MODEL_OPTIONS.timeoutMs) {
  const sdk = new Anthropic({ apiKey: "test-key", baseURL: "https://api.anthropic.test", fetch: fetchImpl });
  return new AnthropicModelClient(sdk, { ...DEFAULT_MODEL_OPTIONS, timeoutMs });
}

function message(overrides: Record<string, unknown>) {
  return Response.json({
    id: "msg_test",
    type: "message",
    role: "assistant",
    model: "claude-opus-5-5",
    content: [{ type: "text", text: '{"title":"x"}' }],
    stop_reason: "end_turn",
    stop_sequence: null,
    stop_details: null,
    usage: { input_tokens: 300, output_tokens: 120, cache_read_input_tokens: 900, cache_creation_input_tokens: 0 },
    ...overrides,
  });
}

Deno.test("sends structured output, effort, fallback beta and a cached system prompt", async () => {
  let seen: { url: string; headers: Headers; body: Record<string, unknown> } | undefined;
  const client = clientWith((input, init) => {
    seen = { url: String(input), headers: new Headers(init?.headers), body: JSON.parse(String(init?.body)) };
    return Promise.resolve(message({}));
  });
  const reply = await client.complete(request);

  assert(seen);
  assert(seen.url.startsWith("https://api.anthropic.test/v1/messages"), seen.url);
  assert(seen.headers.get("anthropic-beta")?.includes("server-side-fallback-2026-07-01"));
  assertEquals(seen.body.model, "claude-opus-5-5");
  assertEquals(seen.body.fallbacks, "default");
  assertEquals("betas" in seen.body, false);
  const outputConfig = seen.body.output_config as { effort: string; format: { type: string; schema: unknown } };
  assertEquals(outputConfig.effort, "medium");
  assertEquals(outputConfig.format.type, "json_schema");
  assertEquals((seen.body.system as Array<Record<string, unknown>>)[0], {
    type: "text",
    text: "SYSTEM",
    cache_control: { type: "ephemeral" },
  });
  assertEquals(seen.body.messages, [{ role: "user", content: "USER" }]);
  assertEquals("temperature" in seen.body, false);

  assertEquals(reply, {
    type: "text",
    text: '{"title":"x"}',
    stopReason: "end_turn",
    model: "claude-opus-5-5",
    usage: { inputTokens: 1200, outputTokens: 120 },
  });
});

Deno.test("a refusal is reported as a refusal with its category", async () => {
  const client = clientWith(() =>
    Promise.resolve(message({
      content: [],
      stop_reason: "refusal",
      stop_details: { type: "refusal", category: "cyber", explanation: null },
    }))
  );
  const reply = await client.complete(request);
  assertEquals(reply.type, "refusal");
  assert(reply.type === "refusal" && reply.category === "cyber");
});

Deno.test("a slow call becomes ModelTimeoutError, with no SDK retries", async () => {
  let calls = 0;
  const client = clientWith((_input, init) => {
    calls++;
    return new Promise((_resolve, reject) => {
      init?.signal?.addEventListener("abort", () => reject(new DOMException("aborted", "AbortError")));
    });
  }, 50);
  await assertRejects(() => client.complete(request), ModelTimeoutError);
  assertEquals(calls, 1);
});

Deno.test("an API error becomes ModelUnavailableError with its status, with no SDK retries", async () => {
  let calls = 0;
  const client = clientWith(() => {
    calls++;
    return Promise.resolve(
      Response.json({ type: "error", error: { type: "overloaded_error", message: "Overloaded" } }, { status: 529 }),
    );
  });
  const error = await assertRejects(() => client.complete(request), ModelUnavailableError);
  assertEquals((error as ModelUnavailableError).status, 529);
  assertEquals(calls, 1);
});
