// Optional ModelClient that runs `claude -p` (Claude Code) instead of calling the API,
// so the eval can see real model output without an API key. It uses the Claude plan
// you're signed in with, and Claude Code adds its own context, so treat its scores as
// rough. It runs from an empty folder with no tools, MCP servers or settings.

import {
  type ModelClient,
  type ModelReply,
  type ModelRequest,
  ModelTimeoutError,
  ModelUnavailableError,
} from "../../../supabase/functions/draft-poll/types.ts";

export interface ClaudeCliOptions {
  model?: string; // e.g. "opus"; default is Claude Code's own default
  timeoutMs: number;
  scratchDir: string; // an empty folder to run in
}

export class ClaudeCliModelClient implements ModelClient {
  constructor(private readonly options: ClaudeCliOptions) {}

  async complete(request: ModelRequest): Promise<ModelReply> {
    const args = [
      "-p",
      "--output-format",
      "json",
      "--system-prompt",
      request.system,
      "--tools",
      "",
      "--strict-mcp-config",
      "--setting-sources",
      "",
      "--disable-slash-commands",
      "--no-session-persistence",
      ...(this.options.model ? ["--model", this.options.model] : []),
    ];
    const child = new Deno.Command("claude", {
      args,
      cwd: this.options.scratchDir,
      stdin: "piped",
      stdout: "piped",
      stderr: "null",
      signal: AbortSignal.timeout(this.options.timeoutMs),
    }).spawn();
    const writer = child.stdin.getWriter();
    await writer.write(new TextEncoder().encode(request.user));
    await writer.close();

    let output;
    try {
      output = await child.output();
    } catch (error) {
      if (error instanceof DOMException && error.name === "TimeoutError") throw new ModelTimeoutError();
      throw new ModelUnavailableError();
    }
    if (output.signal === "SIGTERM") throw new ModelTimeoutError();
    if (!output.success) throw new ModelUnavailableError();

    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(new TextDecoder().decode(output.stdout));
    } catch {
      throw new ModelUnavailableError();
    }
    if (parsed.is_error === true || typeof parsed.result !== "string") throw new ModelUnavailableError();
    const usage = (parsed.usage ?? {}) as Record<string, number | undefined>;
    return {
      type: "text",
      text: parsed.result,
      stopReason: "end_turn",
      model: `claude-cli${this.options.model ? `:${this.options.model}` : ""}`,
      usage: {
        inputTokens: (usage.input_tokens ?? 0) + (usage.cache_read_input_tokens ?? 0) +
          (usage.cache_creation_input_tokens ?? 0),
        outputTokens: usage.output_tokens ?? 0,
      },
    };
  }
}
