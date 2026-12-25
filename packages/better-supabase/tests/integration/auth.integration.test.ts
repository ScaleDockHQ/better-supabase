import { pipeline } from "@supabase/middleware";
import { withSupabase } from "@supabase/server";
import { withPostgresClient } from "@supabase/server/middleware/postgres";
import { createServerClient } from "@supabase/ssr";
import { createClient } from "@supabase/supabase-js";
import { QueryClient } from "@tanstack/react-query";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import type { CookieRecord } from "../../src/auth/session.ts";

import { resolveAuth } from "../../src/auth/resolve.ts";
import { verifySession } from "../../src/auth/revocation.ts";
import { ssrSession, sessionCookieName } from "../../src/auth/session.ts";
import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { createClient as createBetterClient } from "../../src/client/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { parseEnv } from "../../src/env/index.ts";
import { createPostgres } from "../../src/postgres/pool.ts";
import {
  withBetterDb,
  withBetterPostgres,
} from "../../src/server/entries/upstream.ts";
import { createServer } from "../../src/server/server.ts";
import { moduleBody } from "../../src/sql/render.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { writeSession } from "../fixtures/session-cookies.ts";
import { deleteAudit } from "./audit-cleanup.ts";
import { stackDbUrl, stackUrl } from "./stack-env.ts";

const url = stackUrl();
const dbUrl = stackDbUrl();

const publishableKey =
  process.env["SUPABASE_PUBLISHABLE_KEY"] ??
  "sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH";

const secretKey =
  process.env["SUPABASE_SECRET_KEY"] ??
  "sb_secret_N7UND0UgjKTVK-Uodkm0Hg_xSvEMPvz";

const ACME = "00000000-0000-4000-8000-000000000001";

async function reachable(): Promise<boolean> {
  try {
    const response = await fetch(`${url}/auth/v1/health`, {
      headers: { apikey: publishableKey },
      signal: AbortSignal.timeout(1000),
    });

    return response.ok;
  } catch {
    return false;
  }
}

const live = await reachable();

describe.skipIf(!live)("auth against the local stack", () => {
  const env = parseEnv({
    SUPABASE_URL: url,
    SUPABASE_PUBLISHABLE_KEY: publishableKey,
    SUPABASE_SECRET_KEY: secretKey,
    SUPABASE_DB_URL: dbUrl,
  }).env!;

  const admin = createClient(url, secretKey, {
    auth: { persistSession: false },
  });

  const email = `auth-${crypto.randomUUID()}@example.com`;
  const password = "correct horse battery staple 42";
  let userId: string;
  let postgres: ReturnType<typeof createPostgres>;

  // Vitest still runs the body of a skipped suite, so nothing here may touch the stack.
  beforeAll(async () => {
    const { data: created, error } = await admin.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      app_metadata: { tenant_id: ACME },
    });

    if (error) {
      throw error;
    }

    userId = created.user.id;
    postgres = createPostgres({ connectionString: dbUrl, max: 2 });
    // The tenant scope reads the claim only for a member; deleting the user
    // removes the membership.
    await postgres.admin.queryRaw(
      `insert into public.memberships (organization_id, user_id, role)
       select $1, $2, r.id from better_supabase.roles r where r.key = 'member'`,
      [ACME, userId],
    );
  });

  afterAll(async () => {
    await admin.auth.admin.deleteUser(userId);
    await postgres.end();
  });

  const name = sessionCookieName(url);

  async function signInCookies(): Promise<CookieRecord[]> {
    let jar: CookieRecord[] = [];

    const client = createServerClient(url, publishableKey, {
      cookies: {
        getAll: () => jar,
        setAll: (cookies) => {
          jar = writeSessionJar(jar, cookies);
        },
      },
    });

    const { error: signInError } = await client.auth.signInWithPassword({
      email,
      password,
    });

    if (signInError) {
      throw signInError;
    }

    return jar;
  }

  function writeSessionJar(
    jar: CookieRecord[],
    cookies: { name: string; value: string; options: { maxAge?: number } }[],
  ): CookieRecord[] {
    const next = new Map(jar.map((cookie) => [cookie.name, cookie.value]));

    for (const cookie of cookies) {
      if (cookie.options.maxAge === 0 || cookie.value === "") {
        next.delete(cookie.name);
      } else {
        next.set(cookie.name, cookie.value);
      }
    }

    return [...next].map(([cookieName, value]) => ({
      name: cookieName,
      value,
    }));
  }

  const toRequest = (cookies: readonly CookieRecord[]) =>
    new Request("http://app.test/", {
      headers: {
        cookie: cookies
          .map((cookie) => `${cookie.name}=${encodeURIComponent(cookie.value)}`)
          .join("; "),
      },
    });

  it("reads sessions written by @supabase/ssr and verifies them against the JWKS", async () => {
    const cookies = await signInCookies();

    expect(await ssrSession(cookies, name)).toMatchObject({
      access_token: expect.any(String),
    });

    const { auth, cookies: writes } = await resolveAuth(toRequest(cookies), {
      env,
    });

    expect(auth).toMatchObject({
      kind: "user",
      source: "cookie",
      user: { id: userId, email },
    });
    expect(writes).toEqual([]);
  });

  it("refreshes an expiring session with the real refresh token", async () => {
    const cookies = await signInCookies();
    const session = (await ssrSession(cookies, name))!;

    const expiring = writeSession(cookies, name, {
      ...session,
      expires_at: Math.floor(Date.now() / 1000) + 5,
    });

    const jar = expiring
      .map(({ name: cookieName, value }) => ({ name: cookieName, value }))
      .filter((cookie) => cookie.value);

    const resolution = await resolveAuth(toRequest(jar), {
      env,
      refresh: true,
    });

    expect(resolution.auth).toMatchObject({
      kind: "user",
      user: { id: userId },
    });

    const refreshed = (await ssrSession(resolution.requestCookies, name))!;

    expect(refreshed.refresh_token).not.toBe(session.refresh_token);
    expect(resolution.headers["cache-control"]).toContain("no-store");
  });

  it("binds repositories to the caller through createServer", async () => {
    const betterSupabase = createSupabase(schema).use(membershipsExtension());
    const server = createServer(betterSupabase, { env, postgres });
    const cookies = await signInCookies();
    const ctx = await server.context(toRequest(cookies));

    expect(ctx.auth.kind).toBe("user");

    const viaRest = await ctx.db.customers
      .list({ select: ["name"], orderBy: { name: "asc" } })
      .orThrow();

    const viaSql = await ctx
      .sql!.customers.list({ select: ["name"], orderBy: { name: "asc" } })
      .orThrow();

    expect(viaSql).toEqual(viaRest);
    expect(viaRest.length).toBeGreaterThan(0);

    const acting = await server
      .actingAs(userId, { tenant_id: ACME })
      .customers.count()
      .orThrow();

    expect(acting).toBe(viaRest.length);

    const all = await server
      .admin({ tenant: ACME })
      .customers.count({ allTenants: true })
      .orThrow();

    expect(all).toBeGreaterThanOrEqual(acting);
  });

  it("counts a table whose columns the user may read in part", async () => {
    const server = createServer(createSupabase(schema), { env, postgres });
    const { db } = await server.context(toRequest(await signInCookies()));

    const note = await server
      .admin()
      .clientNotes.create({ organizationId: ACME, clientName: "Counted" })
      .orThrow();

    try {
      const where = { id: note.id };

      expect(await db.clientNotes.count({ mode: "exact" }).orThrow()).toBe(
        await db.clientNotes
          .list({ select: ["id"] })
          .orThrow()
          .then((rows) => rows.length),
      );
      expect(
        await db.clientNotes.count({ where, mode: "exact" }).orThrow(),
      ).toBe(1);
      expect(
        await db.clientNotes
          .count({
            where: { ...where, organization: { id: ACME } },
            mode: "exact",
          })
          .orThrow(),
      ).toBe(1);

      const stale = await db.clientNotes.update(
        note.id,
        { clientName: "Changed" },
        { expect: { clientName: "Other" }, select: ["id"] },
      );

      expect(stale.error?.kind).toBe("stale");
    } finally {
      await server.admin().clientNotes.delete(note.id).orThrow();
    }
  });

  it("runs a recorded job context as the user, with RLS", async () => {
    const server = createServer(createSupabase(schema), { env, postgres });
    const ctx = await server.context(toRequest(await signInCookies()));
    const own = await ctx.db.customers.count().orThrow();
    const actor = ctx.db.$context.actor!;
    const asUser = await server.forContext({ actor, tenant: ACME }).orThrow();

    expect(await asUser.customers.count().orThrow()).toBe(own);

    const elsewhere = await server
      .forContext({ actor, tenant: crypto.randomUUID() })
      .orThrow();

    expect(await elsewhere.customers.count().orThrow()).toBe(0);
    expect(own).toBeGreaterThan(0);
    expect(await server.admin().customers.count().orThrow()).toBeGreaterThan(0);

    const refused = await server.forContext(server.admin().$context);

    expect(refused.error).toMatchObject({ kind: "forbidden" });
  });

  it("records the impersonating admin in the audit log", async () => {
    const betterSupabase = createSupabase(schema).use(membershipsExtension());
    const server = createServer(betterSupabase, { env, postgres });
    const admin = crypto.randomUUID();
    await postgres.admin.queryRaw(moduleBody("audit", { rerunnable: true })!);
    await postgres.admin.queryRaw(
      "select better_supabase.audit('public.customers')",
    );
    let id: string | undefined;

    try {
      const row = await server
        .actingAs(
          userId,
          { tenant_id: ACME },
          { actor: admin, reason: "support ticket 42" },
        )
        .customers.create(
          { name: `Impersonated ${crypto.randomUUID()}`, organizationId: ACME },
          { select: ["id"] },
        )
        .orThrow();

      id = row.id;

      const log = await postgres.admin.queryRaw<{
        actor_id: string;
        impersonated_by: string;
        impersonation_reason: string;
      }>(
        `select actor_id, impersonated_by, impersonation_reason from better_supabase.audit_events
         where table_name = 'public.customers' and record_id = $1`,
        [id],
      );

      expect(log).toEqual([
        {
          actor_id: userId,
          impersonated_by: admin,
          impersonation_reason: "support ticket 42",
        },
      ]);
    } finally {
      await postgres.admin.queryRaw(
        "select better_supabase.unaudit('public.customers')",
      );

      if (id) {
        await postgres.admin.queryRaw("delete from customers where id = $1", [
          id,
        ]);
        await postgres.admin.queryRaw(deleteAudit("record_id = $1"), [id]);
      }
    }
  });

  it("follows the session in the browser client", async () => {
    const betterSupabase = createSupabase(schema).use(membershipsExtension());

    const browser = createBetterClient(betterSupabase, {
      client: createClient(url, publishableKey, {
        auth: { persistSession: false },
      }),
    });

    const seen: string[] = [];

    const stop = browser.auth.subscribe(() =>
      seen.push(browser.auth.current().status),
    );

    await browser.supabase.auth.signInWithPassword({ email, password });
    await vi.waitFor(() => {
      expect(browser.auth.current().status).toBe("signed-in");
    });

    expect(browser.db.$context.actor).toMatchObject({
      id: userId,
      kind: "user",
      email,
    });

    const queryClient = new QueryClient();

    const customers = await queryClient.query(
      browser.queries.customers.list({ select: ["name"] }),
    );

    expect(customers.length).toBeGreaterThan(0);

    await browser.supabase.auth.signOut();
    await vi.waitFor(() => {
      expect(browser.auth.current().status).toBe("signed-out");
    });

    expect(browser.db.$context.actor).toMatchObject({ kind: "anon" });
    expect(seen).toContain("signed-in");

    stop();
  });

  it("plugs into @supabase/server pipelines as ctx.db and ctx.sql", async () => {
    const betterSupabase = createSupabase(schema);

    const { data: signIn } = await createClient(url, publishableKey, {
      auth: { persistSession: false },
    }).auth.signInWithPassword({ email, password });

    const serverEnv = {
      url,
      publishableKeys: { default: publishableKey },
      secretKeys: { default: secretKey },
      jwks: env.jwksUrl,
    };

    const handler = pipeline(
      [
        withSupabase({ auth: "user", env: serverEnv }),
        withBetterDb(betterSupabase)(),
        withPostgresClient({ connectionString: dbUrl }),
        withBetterPostgres(betterSupabase)(),
      ],
      async (_req, ctx) => {
        const rest = await ctx.db.customers.count().orThrow();
        const sql = await ctx.sql.customers.count().orThrow();

        return Response.json({ rest, sql, actor: ctx.db.$context.actor });
      },
    );

    const response = await handler(
      new Request("http://api.test/", {
        headers: {
          authorization: `Bearer ${signIn.session!.access_token}`,
          apikey: publishableKey,
        },
      }),
    );

    const body = (await response.json()) as {
      rest: number;
      sql: number;
      actor: unknown;
    };

    expect(response.status).toBe(200);
    expect(body.rest).toBe(body.sql);
    expect(body.actor).toMatchObject({ id: userId, kind: "user" });
  });

  it("rejects the access token of a signed-out session with verifySession", async () => {
    const client = createClient(url, publishableKey, {
      auth: { persistSession: false },
    });

    const { data, error } = await client.auth.signInWithPassword({
      email,
      password,
    });

    if (error) {
      throw error;
    }

    const token = data.session.access_token;

    const auth = await resolveAuth(
      new Request("https://app.test/", {
        headers: { authorization: `Bearer ${token}` },
      }),
      { env },
    );

    expect(auth.auth.kind).toBe("user");
    expect(await verifySession(postgres.admin, auth.auth)).toBeUndefined();

    await client.auth.signOut({ scope: "global" });

    const after = await resolveAuth(
      new Request("https://app.test/", {
        headers: { authorization: `Bearer ${token}` },
      }),
      { env },
    );

    expect(after.auth.kind).toBe("user");
    expect(await verifySession(postgres.admin, after.auth)).toMatchObject({
      code: "SESSION_REVOKED",
    });
  });
});
