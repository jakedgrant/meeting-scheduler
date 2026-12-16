import { logEvent } from "../diagnostics.ts";
import { base64url, pkceChallenge, sha256, TokenCipher } from "./crypto.ts";
import { CALENDAR_SCOPE, GoogleCalendarProvider } from "./google.ts";
import { calendarHandler } from "./http.ts";
import { authenticateCalendar } from "./identity.ts";
import {
  CalendarService,
  parseConflictWindow,
  parseOptions,
} from "./service.ts";
import {
  CalendarError,
  type Connection,
  type Identity,
  type OAuthAttempt,
  type Operation,
  type Provider,
  type Repository,
  type Revocation,
  tokenPurpose,
  type TokenSet,
} from "./types.ts";

function assert(value: unknown, message = "Assertion failed"): asserts value {
  if (!value) throw new Error(message);
}
function equal(actual: unknown, expected: unknown) {
  assert(
    JSON.stringify(actual) === JSON.stringify(expected),
    `${JSON.stringify(actual)} != ${JSON.stringify(expected)}`,
  );
}
async function rejects(action: () => unknown, code?: string) {
  try {
    await action();
  } catch (error) {
    if (code) {
      assert(
        error instanceof CalendarError && error.code === code,
        `Expected ${code}`,
      );
    }
    return;
  }
  throw new Error("Expected rejection");
}

const userId = "00000000-0000-4000-8000-000000000001";
const otherId = "00000000-0000-4000-8000-000000000002";
const sessionId = "00000000-0000-4000-8000-000000000003";
const identity: Identity = { userId, sessionId };
const issuer = "https://project.example.test/auth/v1";
const key = base64url(new Uint8Array(32).fill(7));
const nextKey = base64url(new Uint8Array(32).fill(8));
const tokens: TokenSet = {
  accessToken: "google-access-secret",
  refreshToken: "google-refresh-secret",
  expiresIn: 3600,
  scopes: [CALENDAR_SCOPE],
};
const slot = {
  id: "slot",
  start_time: "2026-11-02T15:00:00Z",
  end_time: "2026-11-02T16:00:00Z",
};

// This test adapter models the repository contract; SQL permission, transaction,
// session and fencing semantics are tested separately against Postgres/PGlite.
class MemoryRepository implements Repository {
  rows = new Map<string, Connection>();
  attempts = new Map<string, OAuthAttempt & { consumed?: boolean }>();
  jobs: Revocation[] = [];
  activeSession = true;
  admission: { admitted: boolean; retry_after?: number } = { admitted: true };
  finishFails = false;
  calls: {
    action: Operation;
    userId?: string;
    data: Record<string, unknown>;
  }[] = [];
  call<T>(
    action: Operation,
    id?: string,
    data: Record<string, unknown> = {},
  ): Promise<T> {
    this.calls.push({ action, userId: id, data });
    let result: unknown = null;
    const row = id ? this.rows.get(id) : undefined;
    switch (action) {
      case "session":
        result = this.activeSession && id === userId &&
          data.session_id === sessionId;
        break;
      case "read":
        result = row ? structuredClone(row) : null;
        break;
      case "pending_revocation":
        result = this.jobs.some((job) => job.user_id === id);
        break;
      case "begin": {
        if (
          row?.refresh_token_ciphertext || [...this.attempts.values()].some(
            (attempt) => attempt.user_id === id && attempt.consumed,
          )
        ) {
          throw new CalendarError(
            "calendar_operation_pending",
            409,
            "Calendar operation pending.",
          );
        }
        const connection: Connection = row ??
          {
            user_id: id!,
            generation: "",
            credential_version: crypto.randomUUID(),
            access_token_ciphertext: null,
            refresh_token_ciphertext: null,
            expires_at: null,
            provider_subject: null,
            provider_email: null,
            needs_reconnect: false,
          };
        connection.generation = crypto.randomUUID();
        this.rows.set(id!, connection);
        for (const [hash, attempt] of this.attempts) {
          if (attempt.user_id === id) this.attempts.delete(hash);
        }
        this.attempts.set(data.state_hash as string, {
          state_hash: data.state_hash as string,
          user_id: id!,
          generation: connection.generation,
          session_id: data.session_id as string,
          verifier_ciphertext: data.verifier_ciphertext as string,
          return_to: data.return_to as string,
        });
        result = connection.generation;
        break;
      }
      case "consume": {
        const attempt = this.attempts.get(data.state_hash as string);
        if (this.activeSession && attempt && !attempt.consumed) {
          attempt.consumed = true;
          result = structuredClone(attempt);
        }
        break;
      }
      case "connect":
      case "refresh":
      case "rewrap": {
        result = !!row && row.generation === data.generation &&
          (action === "connect"
            ? this.activeSession &&
              !!this.attempts.get(data.state_hash as string)?.consumed &&
              !this.jobs.some((job) => job.user_id === id)
            : row.credential_version === data.credential_version) &&
          (action === "connect" || !!row.refresh_token_ciphertext);
        if (result && row) {
          row.access_token_ciphertext = data.access_token_ciphertext as string;
          row.refresh_token_ciphertext = data
            .refresh_token_ciphertext as string;
          row.credential_version = crypto.randomUUID();
          if (typeof data.expires_at === "string") {
            row.expires_at = data.expires_at;
          }
          if (action === "connect") {
            this.attempts.delete(data.state_hash as string);
            row.needs_reconnect = false;
            row.provider_subject = data.provider_subject as string;
            row.provider_email = data.provider_email as string;
          }
        }
        break;
      }
      case "invalidate":
        if (
          row && row.generation === data.generation &&
          row.credential_version === data.credential_version
        ) row.needs_reconnect = true;
        break;
      case "disconnect":
        if (row) {
          if (row.refresh_token_ciphertext) {
            this.enqueue(id!, row.refresh_token_ciphertext);
          }
          row.generation = crypto.randomUUID();
          row.access_token_ciphertext = null;
          row.refresh_token_ciphertext = null;
          row.expires_at = null;
          row.provider_email = null;
          row.needs_reconnect = false;
        }
        for (const [hash, attempt] of this.attempts) {
          if (attempt.user_id === id && !attempt.consumed) {
            this.attempts.delete(hash);
          }
        }
        break;
      case "finish_callback":
        if (data.token_ciphertext) {
          this.enqueue(id!, data.token_ciphertext as string);
        }
        this.attempts.delete(data.state_hash as string);
        break;
      case "claim_revocations":
        result = this.jobs.filter((job) =>
          (!id || job.user_id === id) && !job.lease_id
        ).slice(0, 20)
          .map((job) => {
            job.lease_id = crypto.randomUUID();
            return { ...job };
          });
        break;
      case "finish_revocation": {
        const index = this.jobs.findIndex((job) =>
          job.id === data.id && job.lease_id === data.lease_id
        );
        if (index >= 0) {
          if (data.success) this.jobs.splice(index, 1);
          else this.jobs[index].lease_id = "";
        }
        break;
      }
      case "rotation_candidates":
        result = [...this.rows.values()].filter((record) =>
          record.refresh_token_ciphertext &&
          JSON.parse(record.refresh_token_ciphertext).key_id !== data.key_id
        ).map((record) => ({ ...record }));
        break;
      case "admit_check":
        result = this.admission.admitted
          ? { admitted: true, id: crypto.randomUUID() }
          : this.admission;
        break;
      case "finish_check":
        if (this.finishFails) {
          return Promise.reject(new Error("storage down"));
        }
        break;
    }
    return Promise.resolve(result as T);
  }
  private enqueue(id: string, ciphertext: string) {
    this.jobs.push({
      id: crypto.randomUUID(),
      user_id: id,
      token_ciphertext: ciphertext,
      lease_id: "",
    });
  }
}

class TestProvider implements Provider {
  exchangeHook?: () => Promise<TokenSet>;
  refreshHook?: () => Promise<TokenSet>;
  busyHook?: () => Promise<{ start: string; end: string }[]>;
  revokeFails = false;
  busyCalls = 0;
  exchanges: { code: string; verifier: string }[] = [];
  refreshes: string[] = [];
  revoked: string[] = [];
  loginHints: (string | undefined)[] = [];
  authorizationURL(state: string, challenge: string, loginHint?: string) {
    this.loginHints.push(loginHint);
    return `https://accounts.google.com/o/oauth2/v2/auth?state=${state}&code_challenge=${challenge}`;
  }
  async exchange(code: string, verifier: string) {
    this.exchanges.push({ code, verifier });
    return this.exchangeHook ? await this.exchangeHook() : { ...tokens };
  }
  userInfo() {
    return Promise.resolve({
      subject: "google-subject",
      email: "calendar@example.test",
    });
  }
  async refresh(value: string) {
    this.refreshes.push(value);
    return this.refreshHook ? await this.refreshHook() : { ...tokens };
  }
  async freeBusy() {
    this.busyCalls++;
    return this.busyHook
      ? await this.busyHook()
      : [{ start: slot.start_time, end: slot.end_time }];
  }
  revoke(value: string) {
    if (this.revokeFails) return Promise.reject(new Error("provider outage"));
    this.revoked.push(value);
    return Promise.resolve();
  }
}

async function fixture(cipher?: TokenCipher) {
  cipher ??= await TokenCipher.create("key1", { key1: key });
  const repository = new MemoryRepository();
  const provider = new TestProvider();
  const service = new CalendarService(repository, provider, cipher, {
    webOrigins: ["https://web.example.test"],
    mobileReturnURL: "meetingscheduler://calendar/callback",
  });
  const verified = (token: string) =>
    Promise.resolve(
      token === "verified-test-token"
        ? {
          sub: userId,
          session_id: sessionId,
          iss: issuer,
          aud: "authenticated",
          role: "authenticated",
          exp: Date.now() / 1000 + 3600,
        }
        : null,
    );
  const handlers = (
    kind: "connection" | "conflicts" | "callback" | "maintenance",
  ) =>
    calendarHandler(kind, {
      service,
      webOrigins: ["https://web.example.test"],
      authenticate: (request) =>
        authenticateCalendar(request, verified, repository, issuer),
      authorizeMaintenance: (request) => {
        if (
          request.headers.get("Authorization") !== "Bearer maintenance-only"
        ) {
          throw new CalendarError(
            "authentication_required",
            401,
            "Authentication required.",
          );
        }
        return Promise.resolve();
      },
    });
  const connect = async () => {
    const start = await service.start(
      identity,
      "web",
      "https://web.example.test",
    );
    const state = new URL(start.authorizationURL).searchParams.get("state")!;
    const result = await service.callback(
      new URLSearchParams({ state, code: "server-only-code" }),
    );
    assert(result.includes("calendar=connected"));
  };
  return { repository, provider, service, cipher, handlers, connect };
}

async function captureLogs(action: () => Promise<unknown>) {
  const originals = {
    info: console.info,
    warn: console.warn,
    error: console.error,
  };
  const lines: string[] = [];
  const record = (...values: unknown[]) => lines.push(values.join(" "));
  Object.assign(console, { info: record, warn: record, error: record });
  try {
    await action();
  } finally {
    Object.assign(console, originals);
  }
  return lines;
}

function request(
  body: unknown,
  token = "verified-test-token",
  extra: Record<string, string> = {},
) {
  return new Request("https://project.example.test/function", {
    method: "POST",
    headers: {
      Authorization: "Bearer " + token,
      "Content-Type": "application/json",
      ...extra,
    },
    body: JSON.stringify(body),
  });
}

Deno.test("AES-GCM is randomized and binds encrypted credentials to owner and purpose", async () => {
  const cipher = await TokenCipher.create("key1", { key1: key });
  const value = await cipher.encrypt(
    "provider-refresh-secret",
    tokenPurpose(userId, "refresh"),
  );
  assert(!value.includes("provider-refresh-secret"));
  assert(
    value !==
      await cipher.encrypt(
        "provider-refresh-secret",
        tokenPurpose(userId, "refresh"),
      ),
  );
  equal(
    await cipher.decrypt(value, tokenPurpose(userId, "refresh")),
    "provider-refresh-secret",
  );
  await rejects(() => cipher.decrypt(value, tokenPurpose(otherId, "refresh")));
  await rejects(() => cipher.decrypt(value, tokenPurpose(userId, "access")));
  const tampered = JSON.parse(value);
  tampered.ciphertext = (tampered.ciphertext[0] === "A" ? "B" : "A") +
    tampered.ciphertext.slice(1);
  await rejects(() =>
    cipher.decrypt(JSON.stringify(tampered), tokenPurpose(userId, "refresh"))
  );
});

Deno.test("versioned key ring reads retired keys and encrypts with the active key", async () => {
  const old = await TokenCipher.create("old", { old: key });
  const value = await old.encrypt("secret", "purpose");
  const next = await TokenCipher.create("next", { old: key, next: nextKey });
  equal(await next.decrypt(value, "purpose"), "secret");
  equal(JSON.parse(await next.encrypt("secret", "purpose")).key_id, "next");
  await rejects(() => TokenCipher.create("next", { old: key }));
  await rejects(() => TokenCipher.create("short", { short: "YQ" }));
  await rejects(() =>
    next.decrypt(
      JSON.stringify({ ...JSON.parse(value), version: 2 }),
      "purpose",
    )
  );
});

Deno.test("PKCE implements the RFC 7636 S256 test vector", async () => {
  equal(
    await pkceChallenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
    "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
  );
});

Deno.test("identity rejects forged tokens and caller-supplied x-user-id without touching privileged storage", async () => {
  const f = await fixture();
  const forged = await f.handlers("connection")(
    request({ action: "status" }, "forged-token"),
  );
  equal(forged.status, 401);
  const headerOnly = await f.handlers("connection")(
    new Request("https://project.example.test/function", {
      method: "POST",
      headers: { "x-user-id": otherId, "Content-Type": "application/json" },
      body: '{"action":"status"}',
    }),
  );
  equal(headerOnly.status, 401);
  equal(f.repository.calls.length, 0);
});

Deno.test("verified claims still require issuer, audience, role, expiry, session and a non-anonymous user", async () => {
  const repository = new MemoryRepository();
  const valid = {
    sub: userId,
    session_id: sessionId,
    iss: issuer,
    aud: "authenticated",
    role: "authenticated",
    exp: Date.now() / 1000 + 3600,
  };
  for (
    const change of [
      { iss: "https://wrong.test" },
      { aud: "wrong" },
      { role: "service_role" },
      { exp: 1 },
      { exp: undefined },
      { session_id: undefined },
      { is_anonymous: true },
    ]
  ) {
    await rejects(
      () =>
        authenticateCalendar(
          request({}),
          () => Promise.resolve({ ...valid, ...change }),
          repository,
          issuer,
        ),
      "authentication_required",
    );
  }
  repository.activeSession = false;
  await rejects(
    () =>
      authenticateCalendar(
        request({}),
        () => Promise.resolve(valid),
        repository,
        issuer,
      ),
    "authentication_required",
  );
});

Deno.test("identity carries the email only of an account that signed in with Google", async () => {
  const repository = new MemoryRepository();
  const valid = {
    sub: userId,
    session_id: sessionId,
    iss: issuer,
    aud: "authenticated",
    role: "authenticated",
    exp: Date.now() / 1000 + 3600,
    email: "person@example.test",
  };
  const email = async (claims: Record<string, unknown>) =>
    (await authenticateCalendar(
      request({}),
      () => Promise.resolve({ ...valid, ...claims }),
      repository,
      issuer,
    )).googleEmail;
  equal(
    await email({ app_metadata: { providers: ["apple", "google"] } }),
    "person@example.test",
  );
  equal(await email({ app_metadata: { providers: ["apple"] } }), undefined);
  equal(await email({ app_metadata: { provider: "google" } }), undefined);
  equal(await email({}), undefined);
  equal(
    await email({ app_metadata: { providers: ["google"] }, email: 7 }),
    undefined,
  );
});

Deno.test("status response contains metadata only and cannot be redirected to another user", async () => {
  const f = await fixture();
  await f.connect();
  const result = await f.handlers("connection")(request({ action: "status" }));
  equal(result.status, 200);
  const text = await result.text();
  assert(
    !/secret|ciphertext|google-subject|access_token|refresh_token/.test(text),
  );
  equal(JSON.parse(text), {
    connected: true,
    accountEmail: "calendar@example.test",
    requiresReconnect: false,
    revocationPending: false,
  });
  equal(
    (await f.handlers("connection")(
      request({ action: "status", user_id: otherId }),
    )).status,
    400,
  );
  equal(
    (await f.handlers("connection")(
      request({
        action: "start",
        target: "web",
        origin: "https://evil.example",
      }),
    )).status,
    400,
  );
  equal(
    (await f.handlers("connection")(
      request({ action: "connect", refresh_token: "client-token" }),
    )).status,
    400,
  );
});

Deno.test("OAuth state stores only a hash and encrypted PKCE verifier, then callback stores only encrypted tokens", async () => {
  const f = await fixture();
  const result = await f.service.start(
    identity,
    "web",
    "https://web.example.test",
  );
  const url = new URL(result.authorizationURL),
    state = url.searchParams.get("state")!;
  assert(state.length === 43);
  const attempt = f.repository.attempts.get(await sha256(state))!;
  assert(attempt && !JSON.stringify(attempt).includes(state));
  const callback = new URLSearchParams({
    state,
    code: "authorization-code",
    redirect_to: "https://evil.example",
  });
  equal(
    await f.service.callback(callback),
    "https://web.example.test/settings?calendar=connected",
  );
  equal(
    await pkceChallenge(f.provider.exchanges[0].verifier),
    url.searchParams.get("code_challenge"),
  );
  const stored = f.repository.rows.get(userId)!;
  assert(!JSON.stringify(stored).includes(tokens.accessToken));
  assert(!JSON.stringify(stored).includes(tokens.refreshToken!));
  await rejects(() => f.service.callback(callback), "invalid_oauth_state");
});

Deno.test("cancelled OAuth leaves no connection and never reflects provider errors into redirects", async () => {
  const f = await fixture();
  const start = await f.service.start(identity, "ios", undefined);
  const state = new URL(start.authorizationURL).searchParams.get("state")!;
  equal(
    await f.service.callback(
      new URLSearchParams({
        state,
        error: "access_denied",
        error_description: "sensitive-provider-detail",
      }),
    ),
    "meetingscheduler://calendar/callback?calendar=cancelled",
  );
  equal((await f.service.status(identity)).connected, false);
});

Deno.test("the web can return to onboarding; nothing else chooses the return location", async () => {
  const f = await fixture();
  const start = await f.service.start(
    identity,
    "web",
    "https://web.example.test",
    "welcome",
  );
  const state = new URL(start.authorizationURL).searchParams.get("state")!;
  equal(
    await f.service.callback(
      new URLSearchParams({ state, code: "server-only-code" }),
    ),
    "https://web.example.test/welcome?step=calendar&calendar=connected",
  );
  for (
    const [target, origin, page] of [
      ["web", "https://web.example.test", "https://evil.example/"],
      ["web", "https://web.example.test", "toString"],
      ["web", "https://web.example.test", "/welcome"],
      ["web", "https://web.example.test", ["welcome"]],
      ["ios", undefined, "welcome"],
      ["android", undefined, "welcome"],
    ]
  ) {
    await rejects(
      () => f.service.start(identity, target, origin, page),
      "invalid_return_target",
    );
  }
  equal(
    (await f.handlers("connection")(
      request({
        action: "start",
        target: "web",
        origin: "https://web.example.test",
        page: "welcome",
      }),
    )).status,
    200,
  );
  equal(
    (await f.handlers("connection")(
      request({
        action: "start",
        target: "web",
        origin: "https://web.example.test",
        page: "polls",
      }),
    )).status,
    400,
  );
  // A stored return location outside the allowlist is refused at callback time.
  const tampered = await f.service.start(
    identity,
    "web",
    "https://web.example.test",
    "welcome",
  );
  const tamperedState = new URL(tampered.authorizationURL).searchParams.get(
    "state",
  )!;
  f.repository.attempts.get(await sha256(tamperedState))!.return_to =
    "https://web.example.test/welcome?step=calendar&next=https://evil.example";
  await rejects(
    () =>
      f.service.callback(
        new URLSearchParams({ state: tamperedState, code: "server-only-code" }),
      ),
    "invalid_return_target",
  );
});

Deno.test("an unticked calendar permission is reported as declined and its grant is revoked", async () => {
  const f = await fixture();
  f.provider.exchangeHook = () =>
    Promise.resolve({ ...tokens, scopes: ["openid", "email"] });
  const start = await f.service.start(
    identity,
    "web",
    "https://web.example.test",
    "welcome",
  );
  const state = new URL(start.authorizationURL).searchParams.get("state")!;
  equal(
    await f.service.callback(
      new URLSearchParams({ state, code: "server-only-code" }),
    ),
    "https://web.example.test/welcome?step=calendar&calendar=declined",
  );
  equal((await f.service.status(identity)).connected, false);
  equal(f.provider.revoked, [tokens.refreshToken]);
  // A missing refresh token with the scope granted is still a plain failure.
  f.provider.exchangeHook = () =>
    Promise.resolve({ ...tokens, refreshToken: undefined });
  const retry = await f.service.start(identity, "ios", undefined);
  equal(
    await f.service.callback(
      new URLSearchParams({
        state: new URL(retry.authorizationURL).searchParams.get("state")!,
        code: "server-only-code",
      }),
    ),
    "meetingscheduler://calendar/callback?calendar=failed",
  );
});

Deno.test("only a web start for a Google sign-in sends a login hint", async () => {
  const f = await fixture();
  const google = { ...identity, googleEmail: "person@example.test" };
  await f.service.start(google, "web", "https://web.example.test");
  await f.service.start(google, "ios", undefined);
  await f.service.start(identity, "web", "https://web.example.test");
  equal(f.provider.loginHints, ["person@example.test", undefined, undefined]);

  const provider = new GoogleCalendarProvider(
    "client",
    "server-secret",
    "https://project.example.test/callback",
  );
  const hinted = new URL(
    provider.authorizationURL("state", "challenge", "person@example.test"),
  ).searchParams;
  equal(
    [
      hinted.get("prompt"),
      hinted.get("include_granted_scopes"),
      hinted.get("login_hint"),
      hinted.get("access_type"),
    ],
    ["consent", "true", "person@example.test", "offline"],
  );
  const plain = new URL(provider.authorizationURL("state", "challenge"))
    .searchParams;
  equal(
    [
      plain.get("prompt"),
      plain.get("include_granted_scopes"),
      plain.has("login_hint"),
    ],
    ["consent select_account", "false", false],
  );
});

Deno.test("a callback issued before disconnect cannot reconnect the account", async () => {
  const f = await fixture();
  const start = await f.service.start(identity, "android", undefined);
  await f.service.disconnect(identity);
  await rejects(
    () =>
      f.service.callback(
        new URLSearchParams({
          state: new URL(start.authorizationURL).searchParams.get("state")!,
          code: "old-code",
        }),
      ),
    "invalid_oauth_state",
  );
  equal((await f.service.status(identity)).connected, false);
});

Deno.test("an exchanging callback blocks reconnect until its failed grant is cleaned up", async () => {
  const f = await fixture();
  const start = await f.service.start(
    identity,
    "web",
    "https://web.example.test",
  );
  let finish!: (value: TokenSet) => void;
  let signal!: () => void;
  const exchanged = new Promise<void>((resolve) => {
    signal = resolve;
  });
  f.provider.exchangeHook = () => {
    signal();
    return new Promise((resolve) => {
      finish = resolve;
    });
  };
  const pending = f.service.callback(
    new URLSearchParams({
      state: new URL(start.authorizationURL).searchParams.get("state")!,
      code: "old-code",
    }),
  );
  await exchanged;
  await f.service.disconnect(identity);
  await rejects(
    () => f.service.start(identity, "ios", undefined),
    "calendar_operation_pending",
  );
  finish(tokens);
  assert((await pending).includes("calendar=failed"));
  equal(f.provider.revoked, [tokens.refreshToken]);
  equal(f.repository.attempts.size, 0);
  f.provider.exchangeHook = undefined;
  await f.connect();
  equal((await f.service.status(identity)).connected, true);
});

Deno.test("reconnect revokes a retained grant before requesting another consent", async () => {
  const f = await fixture();
  await f.connect();
  f.repository.rows.get(userId)!.needs_reconnect = true;
  await f.service.start(identity, "ios", undefined);
  equal(f.provider.revoked, [tokens.refreshToken]);
  equal(f.repository.rows.get(userId)!.refresh_token_ciphertext, null);
});

Deno.test("disconnect clears local credentials before Google revocation and retries failures durably", async () => {
  const f = await fixture();
  await f.connect();
  f.provider.revokeFails = true;
  const status = await f.service.disconnect(identity);
  equal(status.connected, false);
  equal(status.revocationPending, true);
  equal(f.repository.rows.get(userId)!.refresh_token_ciphertext, null);
  assert(!JSON.stringify(f.repository.jobs).includes(tokens.refreshToken!));
  await rejects(
    () => f.service.start(identity, "ios", undefined),
    "revocation_pending",
  );
  f.provider.revokeFails = false;
  equal(await f.service.revokePending(), 1);
  equal((await f.service.status(identity)).revocationPending, false);
  equal(f.provider.revoked[0], tokens.refreshToken);
});

Deno.test("refresh uses actual expiry and preserves an existing refresh token when Google omits rotation", async () => {
  const f = await fixture();
  await f.connect();
  f.repository.rows.get(userId)!.expires_at = new Date(0).toISOString();
  f.provider.refreshHook = () =>
    Promise.resolve({ accessToken: "new-google-access", expiresIn: 1200 });
  const response = await f.service.conflicts(identity, [slot]);
  equal(response.conflictingIds, ["slot"]);
  // Clients label this coverage and treat any other value as unchecked (F16).
  equal(response.coverage, "primary");
  equal(f.provider.refreshes, [tokens.refreshToken]);
  const row = f.repository.rows.get(userId)!;
  equal(
    await f.cipher.decrypt(
      row.refresh_token_ciphertext!,
      tokenPurpose(userId, "refresh"),
    ),
    tokens.refreshToken,
  );
  assert(Date.parse(row.expires_at!) > Date.now() + 1100000);
});

Deno.test("a refresh completing after disconnect cannot restore credentials", async () => {
  const f = await fixture();
  await f.connect();
  f.repository.rows.get(userId)!.expires_at = new Date(0).toISOString();
  let finish!: (value: TokenSet) => void;
  let signal!: () => void;
  const started = new Promise<void>((resolve) => {
    signal = resolve;
  });
  f.provider.refreshHook = () => {
    signal();
    return new Promise((resolve) => {
      finish = resolve;
    });
  };
  const pending = f.service.conflicts(identity, [slot]);
  await started;
  await f.service.disconnect(identity);
  finish(tokens);
  await rejects(() => pending, "connection_changed");
  equal(f.repository.rows.get(userId)!.refresh_token_ciphertext, null);
});

Deno.test("revoked grants require reconnect instead of appearing conflict-free", async () => {
  const f = await fixture();
  await f.connect();
  f.repository.rows.get(userId)!.expires_at = new Date(0).toISOString();
  f.provider.refreshHook = () =>
    Promise.reject(new CalendarError("reconnect_required", 409, "Reconnect."));
  equal(
    (await f.handlers("conflicts")(request({ timeOptions: [slot] }))).status,
    409,
  );
  equal((await f.service.status(identity)).requiresReconnect, true);
});

Deno.test("Google failures are non-successful HTTP responses with no fabricated conflict list", async () => {
  const f = await fixture();
  await f.connect();
  f.provider.busyHook = () =>
    Promise.reject(
      new CalendarError(
        "provider_unavailable",
        503,
        "Could not check calendar.",
      ),
    );
  const response = await f.handlers("conflicts")(
    request({ timeOptions: [slot] }),
  );
  equal(response.status, 503);
  const body = await response.json();
  equal(body.success, false);
  assert(!("conflictingIds" in body));
  equal((await f.service.status(identity)).connected, true);
});

Deno.test("Google 401 is refreshed once and a repeated rejection invalidates the grant", async () => {
  const f = await fixture();
  await f.connect();
  f.provider.busyHook = () =>
    Promise.reject(
      new CalendarError("provider_unauthorized", 401, "Unauthorized."),
    );
  await rejects(
    () => f.service.conflicts(identity, [slot]),
    "provider_unauthorized",
  );
  equal(f.provider.refreshes.length, 1);
  equal((await f.service.status(identity)).requiresReconnect, true);
});

Deno.test("one FreeBusy request covers many slots and honors half-open interval boundaries", async () => {
  let calls = 0;
  const provider = new GoogleCalendarProvider(
    "client",
    "server-secret",
    "https://project.example.test/callback",
    (_input, init) => {
      calls++;
      const input = JSON.parse(init!.body as string);
      equal(input.items, [{ id: "primary" }]);
      return Promise.resolve(Response.json({
        calendars: {
          primary: { busy: [{ start: slot.start_time, end: slot.end_time }] },
        },
      }));
    },
  );
  const f = await fixture();
  await f.connect();
  const service = new CalendarService(f.repository, provider, f.cipher, {
    webOrigins: [],
    mobileReturnURL: "meetingscheduler://calendar/callback",
  });
  const options = [slot, {
    id: "before",
    start_time: "2026-11-02T14:00:00Z",
    end_time: slot.start_time,
  }, {
    id: "after",
    start_time: slot.end_time,
    end_time: "2026-11-02T17:00:00Z",
  }];
  equal((await service.conflicts(identity, options)).conflictingIds, ["slot"]);
  equal(calls, 1);
});

Deno.test("the conflict window widens timed options, asks FreeBusy for the widened span and leaves all-day options alone", async () => {
  let range: { timeMin: string; timeMax: string } | undefined;
  // Busy 13:30-14:30: it ends 30 minutes before the slot starts.
  const provider = new GoogleCalendarProvider(
    "client",
    "server-secret",
    "https://project.example.test/callback",
    (_input, init) => {
      range = JSON.parse(init!.body as string);
      return Promise.resolve(Response.json({
        calendars: {
          primary: {
            busy: [{
              start: "2026-11-02T13:30:00Z",
              end: "2026-11-02T14:30:00Z",
            }],
          },
        },
      }));
    },
  );
  const f = await fixture();
  await f.connect();
  const service = new CalendarService(f.repository, provider, f.cipher, {
    webOrigins: [],
    mobileReturnURL: "meetingscheduler://calendar/callback",
  });
  // The all-day option's stored interval starts 30 minutes after the busy interval ends.
  const allDay = {
    id: "all-day",
    start_time: "2026-11-02T15:00:00Z",
    end_time: "2026-11-03T15:00:00Z",
    all_day: true as const,
  };
  const options = [slot, allDay];

  equal((await service.conflicts(identity, options)).conflictingIds, []);
  equal(range, {
    timeMin: "2026-11-02T15:00:00.000Z",
    timeMax: "2026-11-03T15:00:00.000Z",
    items: [{ id: "primary" }],
  });
  equal((await service.conflicts(identity, options, 15)).conflictingIds, []);
  // Widened intervals stay half-open: ending exactly 30 minutes before is outside a 30-minute window.
  equal((await service.conflicts(identity, options, 30)).conflictingIds, []);
  const widenedCheck = await service.conflicts(identity, options, 60);
  equal(widenedCheck.conflictingIds, ["slot"]);
  // The busy interval comes back with its option, so clients can show when the calendar is busy.
  equal(Object.keys(widenedCheck.busyByOption), ["slot"]);
  equal(widenedCheck.busyByOption.slot.length, 1);
  equal(range, {
    timeMin: "2026-11-02T14:00:00.000Z",
    timeMax: "2026-11-03T15:00:00.000Z",
    items: [{ id: "primary" }],
  });
});

Deno.test("the conflict window is one of the offered choices and counts toward the 93-day bound", async () => {
  equal(parseConflictWindow(undefined), 0);
  for (let minutes = 0; minutes <= 180; minutes += 15) {
    equal(parseConflictWindow(minutes), minutes);
  }
  for (const value of [null, -15, 1, 50, 195, 240, "60", 60.5]) {
    await rejects(() => parseConflictWindow(value), "invalid_conflict_window");
  }
  const last = {
    id: "last",
    start_time: "2027-02-03T14:00:00Z",
    end_time: "2027-02-03T15:00:00Z",
  };
  // Exactly 93 days from the slot's start to the last option's end.
  equal(parseOptions([slot, last]).length, 2);
  await rejects(() => parseOptions([slot, last], 15), "invalid_options");
  equal(parseOptions([{ ...slot, all_day: true }], 120), [{
    ...slot,
    all_day: true,
  }]);
  equal(parseOptions([{ ...slot, all_day: false }]), [slot]);
  await rejects(
    () => parseOptions([{ ...slot, all_day: "yes" }]),
    "invalid_options",
  );
});

Deno.test("HTTP passes the conflict window through and rejects one no client offers", async () => {
  const f = await fixture();
  await f.connect();
  // Ends 10 minutes before the slot starts.
  f.provider.busyHook = () =>
    Promise.resolve([{
      start: "2026-11-02T14:00:00Z",
      end: "2026-11-02T14:50:00Z",
    }]);
  const check = (body: Record<string, unknown>) =>
    f.handlers("conflicts")(request({ timeOptions: [slot], ...body }));
  equal((await (await check({})).json()).conflictingIds, []);
  equal(
    (await (await check({ conflictWindowMinutes: 15 })).json()).conflictingIds,
    ["slot"],
  );
  equal((await check({ conflictWindowMinutes: 50 })).status, 400);
  equal((await check({ conflictWindowMinutes: "15" })).status, 400);
});

Deno.test("FreeBusy per-calendar errors and malformed coverage are failures, even with HTTP 200", async () => {
  for (
    const payload of [
      {
        calendars: {
          primary: { errors: [{ reason: "internalError" }], busy: [] },
        },
      },
      { calendars: {} },
      {
        calendars: {
          primary: { busy: [{ start: "invalid", end: "invalid" }] },
        },
      },
    ]
  ) {
    const provider = new GoogleCalendarProvider(
      "client",
      "secret",
      "https://project.example.test/callback",
      () => Promise.resolve(Response.json(payload)),
    );
    await rejects(
      () => provider.freeBusy("access", slot.start_time, slot.end_time),
      "provider_response_invalid",
    );
  }
});

Deno.test("over budget checks return 429 with Retry-After and do no provider work", async () => {
  const f = await fixture();
  await f.connect();
  f.repository.admission = { admitted: false, retry_after: 17 };
  f.repository.calls = [];
  const response = await f.handlers("conflicts")(
    request({ timeOptions: [slot] }),
  );
  equal(response.status, 429);
  equal(response.headers.get("Retry-After"), "17");
  const body = await response.json();
  equal(body.error, "rate_limited");
  equal(body.retryAfter, 17);
  assert(!("conflictingIds" in body));
  equal(f.provider.busyCalls, 0);
  equal(f.provider.refreshes, []);
  assert(!f.repository.calls.some((call) => call.action === "read"));
  assert(!f.repository.calls.some((call) => call.action === "finish_check"));
});

Deno.test("invalid requests spend no budget and do no provider work", async () => {
  const f = await fixture();
  await f.connect();
  f.repository.calls = [];
  const response = await f.handlers("conflicts")(
    request({ timeOptions: [] }),
  );
  equal(response.status, 400);
  equal(f.provider.busyCalls, 0);
  assert(!f.repository.calls.some((call) => call.action === "admit_check"));
});

Deno.test("a finished check releases its slot on success and failure, without changing the result", async () => {
  const f = await fixture();
  await f.connect();
  const released = () =>
    f.repository.calls.filter((call) => call.action === "finish_check");
  equal(
    (await f.handlers("conflicts")(request({ timeOptions: [slot] }))).status,
    200,
  );
  equal(released().length, 1);
  f.provider.busyHook = () =>
    Promise.reject(
      new CalendarError("provider_unavailable", 503, "Could not check."),
    );
  equal(
    (await f.handlers("conflicts")(request({ timeOptions: [slot] }))).status,
    503,
  );
  equal(released().length, 2);

  f.provider.busyHook = undefined;
  f.repository.finishFails = true;
  let response!: Response;
  const logs = await captureLogs(async () => {
    response = await f.handlers("conflicts")(request({ timeOptions: [slot] }));
  });
  equal(response.status, 200);
  assert(logs.some((line) => line.includes("release_failed")));
});

Deno.test("storage failure while admitting a check fails closed", async () => {
  const f = await fixture();
  await f.connect();
  const call = f.repository.call.bind(f.repository);
  f.repository.call = <T>(
    action: Operation,
    id?: string,
    data?: Record<string, unknown>,
  ) =>
    action === "admit_check"
      ? Promise.reject(
        new CalendarError("calendar_storage_unavailable", 503, "Unavailable."),
      )
      : call<T>(action, id, data);
  equal(
    (await f.handlers("conflicts")(request({ timeOptions: [slot] }))).status,
    503,
  );
  equal(f.provider.busyCalls, 0);
});

Deno.test("Google quota responses are distinguished from other provider failures", async () => {
  const cases: [number, unknown, string][] = [
    [429, {}, "provider_rate_limited"],
    [403, {
      error: { errors: [{ reason: "userRateLimitExceeded" }] },
    }, "provider_rate_limited"],
    [
      403,
      { error: { errors: [{ reason: "forbidden" }] } },
      "provider_unavailable",
    ],
    [403, null, "provider_unavailable"],
    [500, {}, "provider_unavailable"],
  ];
  for (const [status, payload, code] of cases) {
    const provider = new GoogleCalendarProvider(
      "client",
      "secret",
      "https://project.example.test/callback",
      () => Promise.resolve(Response.json(payload, { status })),
    );
    await rejects(
      () => provider.freeBusy("access", slot.start_time, slot.end_time),
      code,
    );
  }
});

Deno.test("logs carry allowlisted fields, trace to the response, and contain no secrets", async () => {
  const secrets = [
    "verified-test-token",
    "cookie-secret",
    "api-key-secret",
    tokens.accessToken,
    tokens.refreshToken!,
    "provider-error-secret",
    "calendar@example.test",
    "server-only-code",
    userId,
    sessionId,
  ];
  const f = await fixture();
  const headers = { Cookie: "session=cookie-secret", apikey: "api-key-secret" };
  let succeeded!: Response, failed!: Response;
  const logs = await captureLogs(async () => {
    await f.connect();
    succeeded = await f.handlers("conflicts")(
      request({ timeOptions: [slot] }, "verified-test-token", headers),
    );
    f.provider.busyHook = () =>
      Promise.reject(new Error("provider-error-secret " + tokens.accessToken));
    failed = await f.handlers("conflicts")(
      request({ timeOptions: [slot] }, "verified-test-token", headers),
    );
    // A callback failing on an unexpected provider error, then a retried revocation.
    const start = await f.service.start(
      identity,
      "web",
      "https://web.example.test",
    );
    f.provider.exchangeHook = () =>
      Promise.reject(new Error("provider-error-secret"));
    await f.handlers("callback")(
      new Request(
        "https://project.example.test/function?code=server-only-code&state=" +
          new URL(start.authorizationURL).searchParams.get("state"),
      ),
    );
    f.repository.jobs = [{
      id: crypto.randomUUID(),
      user_id: userId,
      token_ciphertext: await f.cipher.encrypt(
        tokens.refreshToken!,
        tokenPurpose(userId, "refresh"),
      ),
      lease_id: "",
    }];
    f.provider.revokeFails = true;
    await f.service.revokePending();
  });

  const allowed = new Set([
    "component",
    "code",
    "requestId",
    "jobId",
    "kind",
    "status",
    "durationMs",
  ]);
  const entries = logs.map((line) => JSON.parse(line));
  for (const entry of entries) {
    assert(Object.keys(entry).every((field) => allowed.has(field)));
  }
  for (const secret of secrets) {
    assert(!logs.join("\n").includes(secret), `Logged ${secret}`);
  }
  const traced = (response: Response) =>
    entries.find((entry) =>
      entry.requestId === response.headers.get("X-Request-Id")
    );
  const ok = traced(succeeded);
  equal([ok.code, ok.kind, ok.status], ["ok", "conflicts", 200]);
  assert(typeof ok.durationMs === "number");
  const failure = traced(failed);
  equal([failure.code, failure.status], ["calendar_unavailable", 503]);
  assert(
    entries.some((entry) =>
      entry.component === "calendar_oauth" && entry.requestId
    ),
    "Callback failure carries the request ID",
  );
  assert(
    entries.some((entry) =>
      entry.component === "calendar_revocation" && entry.jobId
    ),
    "Revocation retry carries the job ID",
  );
});

Deno.test("the log helper drops fields outside its allowlist, whatever object it receives", async () => {
  const fields = { requestId: "trace", userId, authorization: "Bearer secret" };
  const [line] = await captureLogs(() =>
    Promise.resolve(logEvent("warn", "component", "code", fields))
  );
  equal(JSON.parse(line), {
    component: "component",
    code: "code",
    requestId: "trace",
  });
});

Deno.test("every OAuth callback outcome logs under its request ID, including failures that throw nothing", async () => {
  const outcomes = async (
    arrange: (
      f: Awaited<ReturnType<typeof fixture>>,
    ) => void,
    extra: Record<string, string>,
  ) => {
    const f = await fixture();
    const start = await f.service.start(
      identity,
      "web",
      "https://web.example.test",
    );
    arrange(f);
    const url = new URL("https://project.example.test/function");
    url.searchParams.set(
      "state",
      new URL(start.authorizationURL).searchParams.get("state")!,
    );
    for (const [name, value] of Object.entries(extra)) {
      url.searchParams.set(name, value);
    }
    let response!: Response;
    const logs = await captureLogs(async () => {
      response = await f.handlers("callback")(new Request(url));
    });
    const requestId = response.headers.get("X-Request-Id");
    return logs.map((line) => JSON.parse(line))
      .filter((entry) =>
        entry.component === "calendar_oauth" && entry.requestId === requestId
      )
      .map((entry) => entry.code);
  };
  equal(await outcomes(() => {}, { code: "server-only-code" }), ["connected"]);
  equal(await outcomes(() => {}, { error: "access_denied" }), ["cancelled"]);
  equal(await outcomes(() => {}, { error: "server_error" }), ["failed"]);
  // A disconnect during the exchange fences the save: connect returns false without throwing.
  equal(
    await outcomes((f) => {
      f.provider.exchangeHook = () => {
        f.repository.rows.get(userId)!.generation = crypto.randomUUID();
        return Promise.resolve({ ...tokens });
      };
    }, { code: "server-only-code" }),
    ["failed"],
  );
  const call = (f: Awaited<ReturnType<typeof fixture>>) => {
    const original = f.repository.call.bind(f.repository);
    f.repository.call = <T>(
      action: Operation,
      id?: string,
      data?: Record<string, unknown>,
    ) =>
      action === "finish_callback"
        ? Promise.reject(new Error("storage down"))
        : original<T>(action, id, data);
  };
  equal(await outcomes(call, { error: "server_error" }), [
    "finish_failed",
    "failed",
  ]);
});

Deno.test("option validation bounds workload and rejects duplicate IDs, naive timestamps and invalid ranges", async () => {
  for (
    const value of [
      [],
      Array(201).fill(slot),
      [slot, slot],
      [{ ...slot, start_time: "2026-11-02T15:00:00" }],
      [{ ...slot, end_time: slot.start_time }],
      [slot, {
        ...slot,
        id: "far",
        start_time: "2027-11-02T15:00:00Z",
        end_time: "2027-11-02T16:00:00Z",
      }],
    ]
  ) {
    await rejects(() => parseOptions(value), "invalid_options");
  }
  equal(parseOptions([slot]), [slot]);
});

Deno.test("HTTP enforces methods, origin allowlists, input size and bearer authentication", async () => {
  const f = await fixture();
  equal(
    (await f.handlers("connection")(
      new Request("https://project.example.test/function"),
    )).status,
    405,
  );
  equal(
    (await f.handlers("connection")(
      request({ action: "status" }, "verified-test-token", {
        Origin: "https://evil.example",
      }),
    )).status,
    403,
  );
  equal(
    (await f.handlers("connection")(
      request({ action: "status", padding: "x".repeat(65536) }),
    )).status,
    413,
  );
  const response = await f.handlers("connection")(
    request({ action: "status" }, "verified-test-token", {
      Origin: "https://web.example.test",
    }),
  );
  equal(
    response.headers.get("Access-Control-Allow-Origin"),
    "https://web.example.test",
  );
  equal(response.headers.get("Cache-Control"), "no-store");
  equal(response.headers.get("Referrer-Policy"), "no-referrer");
});

Deno.test("maintenance requires a separate server credential and key rotation never returns plaintext", async () => {
  const old = await TokenCipher.create("old", { old: key });
  const f = await fixture(old);
  await f.connect();
  const next = await TokenCipher.create("next", { old: key, next: nextKey });
  const service = new CalendarService(f.repository, f.provider, next, {
    webOrigins: [],
    mobileReturnURL: "meetingscheduler://calendar/callback",
  });
  equal(await service.rotateKeys(), 1);
  equal(
    JSON.parse(f.repository.rows.get(userId)!.refresh_token_ciphertext!).key_id,
    "next",
  );
  const handler = calendarHandler("maintenance", {
    service,
    webOrigins: [],
    authenticate: () =>
      Promise.reject(
        new Error("User authentication must not authorize maintenance"),
      ),
    authorizeMaintenance: (req) =>
      req.headers.get("Authorization") === "Bearer maintenance-only"
        ? Promise.resolve()
        : Promise.reject(
          new CalendarError(
            "authentication_required",
            401,
            "Authentication required.",
          ),
        ),
  });
  equal((await handler(request({}))).status, 401);
  const response = await handler(request({}, "maintenance-only"));
  equal(response.status, 200);
  assert(!/google-refresh-secret|ciphertext/.test(await response.text()));
});
