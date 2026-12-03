# draft-poll: "Describe your meeting" for Meetful

A Supabase edge function (Deno, TypeScript) that turns one sentence, like
"30 min with Priya and Dev sometime Tuesday or Wednesday afternoon", into an
editable poll draft. It returns a draft and writes nothing: the app shows the
draft in the create-poll form, and saving still goes through `create_poll`.

## API

`POST /functions/v1/draft-poll` with the user's Supabase session token:

```json
{ "text": "Coffee with Sam tomorrow at 9, 30 minutes", "timeZone": "America/Chicago" }
```

Always 200 for the three outcomes, so the app has one path:

- `{"kind": "draft", "draft": {...}, "prompt_version": "..."}`
- `{"kind": "question", "draft": {...}, "question": "...", "prompt_version": "..."}`
- `{"kind": "fallback", "error": "INVALID_OUTPUT", "text": "..."}`: open the empty form with the text

Errors: 400 bad request or time zone, 401 not signed in, 403 web origin not allowed,
405, 413, 415, 429 with `Retry-After`, 503.

## Files

- `supabase/functions/draft-poll/`: the function. `index.ts` (entry, auth, config),
  `handler.ts` (HTTP), `draft.ts` (one call, one retry, fallback), `prompt.ts`,
  `validate.ts`, `zone.ts` (time zone math with `Intl`, no fixed offsets),
  `anthropic.ts` (SDK client), `rate_limit.ts`, `types.ts`
- `tools/draft-poll-eval/tests/`: 93 tests, no network and no API key
- `tools/draft-poll-eval/eval/`: the 32 test sentences and expected answers, the
  scorer, the bad-output fixtures F1 to F17, and `run_eval.ts` for a real model
- `tools/draft-poll-eval/REPORT.md`: what passes, what fails, what's left

## Commands (Deno 2.x, from `tools/draft-poll-eval/`)

```
deno task test                                        # all tests, offline
deno task check                                       # type check
deno lint && deno fmt --check
ANTHROPIC_API_KEY=... deno task eval                  # live eval, billed to that key
ANTHROPIC_API_KEY=... deno task eval --model claude-haiku-5-5 --effort low
deno task eval:claude-cli --model opus                # uses `claude -p` on your Claude plan
```

The function itself follows the repo's `supabase/functions/deno.json`:

```
deno check --frozen --config supabase/functions/deno.json supabase/functions/draft-poll/index.ts
deno lint --config supabase/functions/deno.json supabase/functions/draft-poll/
```

## Shipping it

`supabase/config.toml` already has `[functions.draft-poll]` with `verify_jwt = false`,
like the other user endpoints; the function checks the token itself with `getClaims`.
Still to do, each only on Jake's yes:

1. Secrets: `ANTHROPIC_API_KEY` (required). Optional: `DRAFT_POLL_MODEL` (default
   `claude-opus-5-5`), `DRAFT_POLL_ALLOWED_WEB_ORIGINS` (defaults to
   `CALENDAR_ALLOWED_WEB_ORIGINS`). `SUPABASE_URL` and `SUPABASE_ANON_KEY` come with
   the platform.
2. A lasting rate-limit table; the limiter is in memory per instance today.
3. Deploy: `supabase functions deploy draft-poll --no-verify-jwt`.
