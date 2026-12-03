// ModelClient over the official Anthropic SDK: structured outputs with the draft
// schema, refusals reported as refusals, and the SDK's own retries off so the
// orchestrator owns the one retry and the latency budget.

import Anthropic from "npm:@anthropic-ai/sdk@1.14.0";
import { DRAFT_SCHEMA } from "./prompt.ts";
import {
  type ModelClient,
  type ModelReply,
  type ModelRequest,
  ModelTimeoutError,
  ModelUnavailableError,
} from "./types.ts";

export interface AnthropicModelOptions {
  model: string;
  effort: "low" | "medium" | "high";
  maxTokens: number;
  timeoutMs: number;
}

export const DEFAULT_MODEL_OPTIONS: AnthropicModelOptions = {
  model: "claude-opus-5-5",
  effort: "medium",
  maxTokens: 16000,
  timeoutMs: 15_000,
};

export class AnthropicModelClient implements ModelClient {
  constructor(
    private readonly client: Anthropic,
    private readonly options: AnthropicModelOptions = DEFAULT_MODEL_OPTIONS,
  ) {}

  async complete(request: ModelRequest): Promise<ModelReply> {
    let response;
    try {
      response = await this.client.beta.messages.create(
        {
          model: this.options.model,
          max_tokens: this.options.maxTokens,
          // If the model declines on a safety classifier, the API retries on a fallback model in the same call.
          betas: ["server-side-fallback-2026-07-01"],
          fallbacks: "default",
          output_config: {
            effort: this.options.effort,
            format: { type: "json_schema", schema: DRAFT_SCHEMA },
          },
          system: [{
            type: "text",
            text: request.system,
            cache_control: { type: "ephemeral" },
          }],
          messages: [{ role: "user", content: request.user }],
        },
        { timeout: this.options.timeoutMs, maxRetries: 0 },
      );
    } catch (error) {
      if (error instanceof Anthropic.APIConnectionTimeoutError) {
        throw new ModelTimeoutError();
      }
      if (error instanceof Anthropic.APIError) {
        throw new ModelUnavailableError(error.status ?? null);
      }
      throw new ModelUnavailableError();
    }

    const usage = {
      inputTokens: response.usage.input_tokens +
        (response.usage.cache_read_input_tokens ?? 0) +
        (response.usage.cache_creation_input_tokens ?? 0),
      outputTokens: response.usage.output_tokens,
    };
    if (response.stop_reason === "refusal") {
      return {
        type: "refusal",
        category: response.stop_details?.category ?? null,
        model: response.model,
        usage,
      };
    }
    let text = "";
    for (const block of response.content) {
      if (block.type === "text") text += block.text;
    }
    return {
      type: "text",
      text,
      stopReason: response.stop_reason,
      model: response.model,
      usage,
    };
  }
}
