// Runs the 32 drill sentences through draftPoll with a real model and scores them.
// Every run is billed (API) or uses your plan (claude-cli), so it is never run by tests.
//
//   ANTHROPIC_API_KEY=... deno task eval                  Opus 5.5, effort medium
//   ANTHROPIC_API_KEY=... deno task eval --model claude-haiku-5-5 --effort low
//   deno task eval:claude-cli [--model opus]               no API key; rough scores
//   ... --only 9,19,20,21                                  a subset
//
// Results go to eval/results/<time>-<model>-<prompt version>.json.

import Anthropic from "npm:@anthropic-ai/sdk@1.14.0";
import { AnthropicModelClient, DEFAULT_MODEL_OPTIONS } from "../../../supabase/functions/draft-poll/anthropic.ts";
import { draftPoll } from "../../../supabase/functions/draft-poll/draft.ts";
import { PROMPT_VERSION } from "../../../supabase/functions/draft-poll/prompt.ts";
import type { ModelClient } from "../../../supabase/functions/draft-poll/types.ts";
import { ClaudeCliModelClient } from "./claude_cli_client.ts";
import { scoreCase, summarize } from "./score.ts";
import { EVAL_NOW, EVAL_TIME_ZONE, SENTENCES } from "./sentences.ts";

function flag(name: string): string | undefined {
  const index = Deno.args.indexOf(`--${name}`);
  return index >= 0 ? Deno.args[index + 1] : undefined;
}

const useCli = Deno.args.includes("--claude-cli");
const modelName = flag("model") ?? (useCli ? undefined : DEFAULT_MODEL_OPTIONS.model);
const effort = (flag("effort") ?? DEFAULT_MODEL_OPTIONS.effort) as "low" | "medium" | "high";
const only = flag("only")?.split(",").map(Number);

let model: ModelClient;
if (useCli) {
  const scratchDir = "eval/.scratch";
  await Deno.mkdir(scratchDir, { recursive: true });
  model = new ClaudeCliModelClient({ model: modelName, timeoutMs: 120_000, scratchDir });
} else {
  const apiKey = Deno.env.get("ANTHROPIC_API_KEY");
  if (!apiKey) {
    console.error("Set ANTHROPIC_API_KEY, or run with --claude-cli.");
    Deno.exit(1);
  }
  // baseURL is explicit so a stray ANTHROPIC_BASE_URL can't redirect the key.
  const sdk = new Anthropic({ apiKey, baseURL: "https://api.anthropic.com" });
  model = new AnthropicModelClient(sdk, { ...DEFAULT_MODEL_OPTIONS, model: modelName!, effort });
}

const cases = SENTENCES.filter((s) => !only || only.includes(s.id));
const rows = [];
for (const sentence of cases) {
  const started = performance.now();
  const result = await draftPoll({ text: sentence.text, now: EVAL_NOW, timeZone: EVAL_TIME_ZONE }, model);
  const latencyMs = Math.round(performance.now() - started);
  const score = scoreCase(sentence, result);
  rows.push({ ...score, latencyMs, usage: result.meta.usage, result });
  const label = sentence.text.length > 48 ? sentence.text.slice(0, 45) + "..." : sentence.text;
  console.log(
    `${score.pass ? "PASS" : "FAIL"} #${String(sentence.id).padStart(2)} ${
      score.got.padEnd(17)
    } ${score.modelCalls} call(s) ${(latencyMs / 1000).toFixed(1).padStart(5)}s  ${label}`,
  );
  for (const problem of score.problems) console.log(`        ${problem}`);
}

const summary = summarize(rows);
const latencies = rows.filter((r) => r.modelCalls > 0).map((r) => r.latencyMs).sort((a, b) => a - b);
const pct = (p: number) =>
  latencies.length ? latencies[Math.min(latencies.length - 1, Math.floor(p * latencies.length))] : 0;
const tokens = rows.reduce((t, r) => ({ in: t.in + r.usage.inputTokens, out: t.out + r.usage.outputTokens }), {
  in: 0,
  out: 0,
});
console.log(
  `\n${summary.passed}/${summary.total} passed  (prompt ${PROMPT_VERSION}, model ${modelName ?? "claude-cli default"})`,
);
console.log(`failed: ${summary.failedIds.join(", ") || "none"}`);
console.log(
  `retries: ${summary.retries}  fallbacks: ${JSON.stringify(summary.fallbackCodes)}  rejections: ${
    JSON.stringify(summary.rejectionCodes)
  }`,
);
console.log(
  `latency p50 ${(pct(0.5) / 1000).toFixed(1)}s, p95 ${
    (pct(0.95) / 1000).toFixed(1)
  }s  tokens in ${tokens.in}, out ${tokens.out}`,
);

await Deno.mkdir("eval/results", { recursive: true });
const stamp = new Date().toISOString().replace(/[:.]/g, "-");
const file = `eval/results/${stamp}-${
  (modelName ?? "claude-cli").replace(/[^a-z0-9.-]/gi, "_")
}-${PROMPT_VERSION}.json`;
await Deno.writeTextFile(
  file,
  JSON.stringify({ promptVersion: PROMPT_VERSION, model: modelName, effort, useCli, summary, rows }, null, 2),
);
console.log(`wrote ${file}`);
