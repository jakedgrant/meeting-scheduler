// Supabase edge function "draft-poll": one sentence in, an editable poll draft out.
// It writes nothing; the app saves through the existing create_poll path.
//
// Secrets it reads: ANTHROPIC_API_KEY (new), SUPABASE_URL and SUPABASE_ANON_KEY
// (provided by Supabase), and the allowed web origins (DRAFT_POLL_ALLOWED_WEB_ORIGINS,
// or the existing CALENDAR_ALLOWED_WEB_ORIGINS when that isn't set).
// Deploy with gateway JWT checks off, like the other functions; the caller's JWT is
// verified here.

import Anthropic from "npm:@anthropic-ai/sdk@1.14.0";
import { createClient } from "npm:@supabase/supabase-js@2.89.0";
import { AnthropicModelClient, DEFAULT_MODEL_OPTIONS } from "./anthropic.ts";
import {
  createHandler,
  type HandlerDependencies,
  HttpError,
  type Identity,
} from "./handler.ts";
import { RateLimiter } from "./rate_limit.ts";

const UUID =
  /^[a-f0-9]{8}-[a-f0-9]{4}-[1-8][a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;

function required(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error("Missing draft-poll configuration");
  return value;
}

function origins(value: string): string[] {
  return value.split(",").map((entry) => {
    const url = new URL(entry.trim());
    const local = url.protocol === "http:" &&
      ["localhost", "127.0.0.1"].includes(url.hostname);
    if (
      (url.protocol !== "https:" && !local) || url.pathname !== "/" ||
      url.search || url.hash
    ) {
      throw new Error("Allowed origins must be origins only");
    }
    return url.origin;
  });
}

function dependencies(): HandlerDependencies {
  const supabaseURL = required("SUPABASE_URL").replace(/\/$/, "");
  const issuer = supabaseURL + "/auth/v1";
  const auth = createClient(supabaseURL, required("SUPABASE_ANON_KEY"), {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
  const model = new AnthropicModelClient(
    new Anthropic({ apiKey: required("ANTHROPIC_API_KEY") }),
    {
      ...DEFAULT_MODEL_OPTIONS,
      model: Deno.env.get("DRAFT_POLL_MODEL") ?? DEFAULT_MODEL_OPTIONS.model,
    },
  );
  return {
    model,
    rateLimiter: new RateLimiter(),
    webOrigins: origins(
      Deno.env.get("DRAFT_POLL_ALLOWED_WEB_ORIGINS") ??
        required("CALENDAR_ALLOWED_WEB_ORIGINS"),
    ),
    now: () => new Date(),
    log: (fields) =>
      console.info(JSON.stringify({ component: "draft_poll", ...fields })),
    async authenticate(request: Request): Promise<Identity> {
      const failure = new HttpError(
        "authentication_required",
        401,
        "Sign in to continue.",
      );
      const header = request.headers.get("Authorization");
      if (
        !header?.startsWith("Bearer ") || header.length <= 7 ||
        header.length > 20000
      ) throw failure;
      // getClaims verifies the signature with the project's signing keys; nothing is trusted from a decoded header.
      const { data, error } = await auth.auth.getClaims(header.substring(7));
      const claims = error ? null : data?.claims;
      const audience = claims?.aud;
      if (
        !claims || typeof claims.sub !== "string" || !UUID.test(claims.sub) ||
        claims.role !== "authenticated" || claims.iss !== issuer ||
        claims.is_anonymous === true ||
        (audience !== "authenticated" &&
          !(Array.isArray(audience) && audience.includes("authenticated"))) ||
        typeof claims.exp !== "number" || claims.exp * 1000 <= Date.now()
      ) throw failure;
      return { userId: claims.sub.toLowerCase() };
    },
  };
}

// Cache only configuration and clients, never a user's token.
let handler: ((request: Request) => Promise<Response>) | undefined;

Deno.serve((request) => {
  try {
    handler ??= createHandler(dependencies());
  } catch {
    console.error(
      JSON.stringify({
        component: "draft_poll",
        code: "configuration_unavailable",
      }),
    );
    return Response.json(
      {
        error: "draft_unavailable",
        message: "Drafting is temporarily unavailable.",
      },
      {
        status: 503,
        headers: {
          "Cache-Control": "no-store",
          "Referrer-Policy": "no-referrer",
        },
      },
    );
  }
  return handler(request);
});
