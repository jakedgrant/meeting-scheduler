// A scripted ModelClient: returns queued replies or throws, and records every request.

import {
  type ModelClient,
  type ModelReply,
  type ModelRequest,
  ModelTimeoutError,
  ModelUnavailableError,
} from "../../../supabase/functions/draft-poll/types.ts";

export type Step =
  | { text: string; stopReason?: string }
  | { timeout: true }
  | { refusal: true }
  | { unavailable: number };

export class ScriptedModel implements ModelClient {
  readonly requests: ModelRequest[] = [];
  private readonly steps: Step[];

  constructor(...steps: Step[]) {
    this.steps = steps;
  }

  get calls(): number {
    return this.requests.length;
  }

  complete(request: ModelRequest): Promise<ModelReply> {
    this.requests.push(request);
    const step = this.steps.shift();
    if (!step) return Promise.reject(new Error("ScriptedModel: no reply left"));
    const usage = { inputTokens: 1000, outputTokens: 100 };
    if ("timeout" in step) return Promise.reject(new ModelTimeoutError());
    if ("unavailable" in step) return Promise.reject(new ModelUnavailableError(step.unavailable));
    if ("refusal" in step) return Promise.resolve({ type: "refusal", category: "cyber", model: "fake", usage });
    return Promise.resolve({
      type: "text",
      text: step.text,
      stopReason: step.stopReason ?? "end_turn",
      model: "fake",
      usage,
    });
  }
}

export const fixture = (name: string) => Deno.readTextFileSync(new URL(`../eval/fixtures/${name}`, import.meta.url));
