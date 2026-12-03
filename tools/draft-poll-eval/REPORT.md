# draft-poll test report

December 1, 2026. Code in this folder; nothing was deployed or written to Meetful.

## Result

The function is written and every offline check passes: 93 tests, type check, lint.
It has not been run against a real model yet, because that needs an Anthropic API key
or a `claude -p` run on a Claude plan. So the 32 sentences prove the pipeline and the
scorer, not how often Opus 5.5 gets them right.

## What passes

- **Bad-output fixtures:** all 17 behave as the drill says. F1 and F2 are accepted
  (fence stripped, unknown field dropped). F3 to F14 and F17 are rejected with the
  right reason, including F17's wrong offset after the March 14 DST change.
  F15 ends in MODEL_TIMEOUT after two calls, F16 in MODEL_REFUSED after one.
- **Retry checks:** F4 then a valid reply returns the draft on the second call, and
  the second prompt names PARSE_ERROR. F4 twice returns INVALID_OUTPUT with the text kept.
- **32 sentences:** with a fake that gives the right answer, all 32 pass the validator
  and the scorer. Sentences 29 and 30 return EMPTY_INPUT and TOO_LONG with no model call.
- **Injection:** sentence 31 with 50 options is rejected twice and falls back.
  Sentence 32 reaches the model as a JSON string, so its quotes close nothing.
- **HTTP layer:** 401 without a valid session, 403 for other web origins, 400, 413, 415,
  429 with Retry-After, 503 without details. Logs carry codes, tokens and timings, never the sentence.
- **SDK client:** sends structured output, effort, the server-side fallback beta and a
  cached system prompt; maps refusals, timeouts and API errors; never retries on its own.

## What a live run still has to show

The validator stops any reply that breaks a rule, so the app never gets a broken
draft. It can't tell a valid draft from the wrong one. Eleven mistakes in the tests get
through as valid polls, and only the eval catches them:

- next Friday read as Dec 4 (9), Wednesday read as today (10), dinner at 7 AM (14)
- "their time" and "Pacific" ignored (19, 21)
- answering instead of asking for 24, 26 (first 10 slots), 27 and 28
- the iPhone title from 31 kept on a valid option
- Bramble dropped as the location (1)

## What fails

Nothing in the offline suite. Two limits are known:

- The rate limit (20 drafts per user per 10 minutes) lives in memory, per isolate, so
  it is best effort until it moves to a table.
- The Anthropic SDK is pinned to 1.14.0, because 1.15.0 came out yesterday and
  Deno's minimum package age setting blocks packages under a day old.

## What's left to ship

1. Run the eval with a real model, then pick model, effort and timeout from it
   (Opus 5.5 at medium effort and a 15-second timeout per call for now; compare low
   effort and Haiku 5.5).
2. Add `ANTHROPIC_API_KEY` as a Meetful function secret. Needs your yes.
3. A durable per-user rate limit: one table and a migration. Needs your yes.
4. Deploy `draft-poll` with gateway JWT checks off, like the other functions. Needs your yes.
5. iOS: a "Describe your meeting" field that calls the function and fills the
   existing create-poll form; a question shows above the form; a fallback opens the form with the text.

## Choices worth knowing

- The model returns timestamps, as the plan says. The prompt gives it the date, the
  zone's offsets with the next DST changes, and the next 21 days with weekdays, so it
  does no calendar math of its own. Having it return intent and computing times in
  code is the bigger fix if the live run shows date errors.
- Description is capped at 500 characters and the question at 200. The drill doesn't
  set these; both fit `create_poll`'s limits.
