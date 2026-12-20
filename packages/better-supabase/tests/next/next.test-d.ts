import type { JWTClaims, UserClaims } from "@supabase/server";
import type { SupabaseClient } from "@supabase/supabase-js";

import * as v from "valibot";
import { describe, expectTypeOf, it } from "vitest";

import type { AuthState } from "../../src/auth/resolve.ts";
import type { ActionResult, AuthSession } from "../../src/next/index.ts";
import type { ActionInputOf } from "../../src/react/index.ts";
import type { BucketClient } from "../../src/storage/index.ts";
import type { Database } from "../fixtures/generated-camel.ts";

import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { createClient } from "../../src/client/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import { createNext } from "../../src/next/index.ts";
import { createHooks, useSession } from "../../src/react/index.ts";
import { createServer } from "../../src/server/server.ts";
import { defineBucket } from "../../src/storage/index.ts";
import { schema } from "../fixtures/generated-camel.ts";

const bsb = createNext(createSupabase(schema));

describe("next.session", () => {
  it("returns the serializable session union", () => {
    expectTypeOf(bsb.claims()).resolves.toEqualTypeOf<AuthSession>();
    expectTypeOf(useSession).returns.toEqualTypeOf<AuthSession>();
  });

  it("narrows to claims only for users and never exposes the token", () => {
    const session = {} as AuthSession;

    if (session.kind === "user") {
      expectTypeOf(session.claims).toEqualTypeOf<JWTClaims>();
      expectTypeOf(session.user).toEqualTypeOf<UserClaims>();
      expectTypeOf(session).not.toHaveProperty("token");
    }

    expectTypeOf<AuthSession["kind"]>().toEqualTypeOf<
      "user" | "secret" | "apiKey" | "none" | "invalid"
    >();
  });
});

const Claims = v.object({
  tenant_id: v.pipe(v.string(), v.uuid()),
  app_metadata: v.object({ plan: v.picklist(["free", "pro"]) }),
  memberships: v.array(v.object({ scope: v.string(), id: v.string() })),
});

type Claims = v.InferOutput<typeof Claims>;

describe("betterSupabase.claims(schema)", () => {
  const betterSupabase = createSupabase(schema)
    .claims(Claims)
    .use(membershipsExtension());

  it("types the claims of every session and auth state", async () => {
    const typed = createNext(betterSupabase);
    const session = await typed.claims();

    if (session.kind === "user") {
      expectTypeOf(session.claims.tenant_id).toEqualTypeOf<string>();
      expectTypeOf(session.claims.app_metadata.plan).toEqualTypeOf<
        "free" | "pro"
      >();
      expectTypeOf(session.claims.sub).toEqualTypeOf<string>();
    }

    const ctx = await createServer(betterSupabase).context(
      new Request("http://x/"),
    );

    expectTypeOf(ctx.auth).toEqualTypeOf<AuthState<Claims>>();
    expectTypeOf(ctx.auth).toExtend<AuthState>();
  });

  it("keeps an untyped session for untyped definitions", () => {
    expectTypeOf(bsb.claims()).resolves.toEqualTypeOf<AuthSession>();
  });

  it("distinguishes token, claims and actor failures", () => {
    const session = {} as AuthSession<Claims>;

    if (session.kind === "invalid") {
      expectTypeOf(session.reason).toEqualTypeOf<
        "token" | "claims" | "actor"
      >();
    }

    if (session.kind === "user") {
      expectTypeOf(session.actor?.kind).toEqualTypeOf<
        "oauth-client" | "support" | "impersonation" | "agent" | undefined
      >();
      expectTypeOf(session.delegation?.scopes).toEqualTypeOf<
        readonly string[] | undefined
      >();
    }
  });

  it("infers claims in createHooks and takes them in useSession", () => {
    const browser = createClient(betterSupabase);
    const hooks = createHooks<typeof browser>();

    expectTypeOf(hooks.useSession).returns.toEqualTypeOf<AuthSession<Claims>>();
    expectTypeOf(useSession<Claims>()).toEqualTypeOf<AuthSession<Claims>>();
  });

  it("types tenant claim paths", () => {
    membershipsExtension<Claims>({ claim: "tenant_id" });
    membershipsExtension<Claims>({ claim: ["tenant_id", "app_metadata.plan"] });
    // @ts-expect-error not a string claim
    membershipsExtension<Claims>({ claim: "memberships" });
    // @ts-expect-error unknown claim
    membershipsExtension<Claims>({ claim: "org_id" });
    membershipsExtension({ claim: "anything.goes" });
  });
});

const Profile = v.object({ display_name: v.string() });

type Profile = v.InferOutput<typeof Profile>;

describe("betterSupabase.userMetadata(schema)", () => {
  const betterSupabase = createSupabase(schema)
    .claims(Claims)
    .userMetadata(Profile)
    .use(membershipsExtension());

  it("types the profile next to the claims, possibly undefined", async () => {
    const session = await createNext(betterSupabase).claims();

    if (session.kind === "user") {
      expectTypeOf(session.userMetadata).toEqualTypeOf<Profile | undefined>();
      expectTypeOf(session.claims.tenant_id).toEqualTypeOf<string>();
    }

    const ctx = await createServer(betterSupabase).context(
      new Request("http://x/"),
    );

    expectTypeOf(ctx.auth).toEqualTypeOf<AuthState<Claims, Profile>>();
  });

  it("keeps the profile through claims() and use() in either order", () => {
    const later = createSupabase(schema)
      .userMetadata(Profile)
      .use(membershipsExtension())
      .claims(Claims);

    expectTypeOf(createNext(later).claims()).resolves.toEqualTypeOf<
      AuthSession<Claims, Profile>
    >();
  });

  it("infers the profile in createHooks", () => {
    const browser = createClient(betterSupabase);
    const hooks = createHooks<typeof browser>();

    expectTypeOf(hooks.useSession).returns.toEqualTypeOf<
      AuthSession<Claims, Profile>
    >();
  });

  it("leaves the profile unknown without a schema", async () => {
    const session = await bsb.claims();

    if (session.kind === "user") {
      expectTypeOf(session.userMetadata).toEqualTypeOf<unknown>();
    }
  });
});

describe("next.action", () => {
  it("keeps the data type when one path returns err()", () => {
    const action = bsb.action({}, async () => {
      if (Math.random() > 0.5) {
        return err(dbError("forbidden", "no"));
      }

      return ok({ token: "t" });
    });

    expectTypeOf(action).returns.resolves.toEqualTypeOf<
      ActionResult<{ token: string }>
    >();
  });

  it("unwraps an AsyncResult and passes plain values through", () => {
    const fromResult = bsb.action(
      {},
      () => new AsyncResult(Promise.resolve(ok(1))),
    );

    expectTypeOf(fromResult).returns.resolves.toEqualTypeOf<
      ActionResult<number>
    >();

    const plain = bsb.action({}, () => "done" as const);

    expectTypeOf(plain).returns.resolves.toEqualTypeOf<ActionResult<"done">>();
  });
});

describe("resource", () => {
  it("gets the validated input and the request's context", () => {
    bsb.action(
      {
        input: v.object({ id: v.string() }),
        permission: "customers.update",
        resource: async (input, ctx) => {
          expectTypeOf(input).toEqualTypeOf<{ id: string }>();
          expectTypeOf(ctx.tenant).toEqualTypeOf<string | undefined>();
          expectTypeOf(ctx.session).toEqualTypeOf<AuthSession>();
          expectTypeOf(ctx.db).toHaveProperty("customers");

          return { type: "customer", id: input.id };
        },
      },
      () => "done",
    );
    void bsb.require({
      permission: "customers.read",
      resource: (input, ctx) => {
        expectTypeOf(input).toEqualTypeOf<undefined>();
        expectTypeOf(ctx.db).toHaveProperty("customers");

        return { type: "route" };
      },
    });
  });
});

describe("authorize and requireTenant", () => {
  it("narrows ctx.tenant to a string only with requireTenant", () => {
    bsb.action({ requireTenant: true }, (_input, ctx) => {
      expectTypeOf(ctx.tenant).toEqualTypeOf<string>();
      expectTypeOf(ctx.session).toEqualTypeOf<AuthSession>();
    });
    bsb.action({}, (_input, ctx) => {
      expectTypeOf(ctx.tenant).toEqualTypeOf<string | undefined>();
    });
    bsb.action(
      {
        input: v.object({ id: v.string() }),
        authorize: (session, input) => {
          expectTypeOf(session).toEqualTypeOf<AuthSession>();
          expectTypeOf(input).toEqualTypeOf<{ id: string }>();

          return true;
        },
      },
      () => undefined,
    );
    bsb.route(
      (_request, ctx) => {
        expectTypeOf(ctx.tenant).toEqualTypeOf<string>();
      },
      { requireTenant: true },
    );
    bsb.route(
      {
        requireTenant: true,
        input: {
          params: v.object({ id: v.string() }),
          body: v.object({ count: v.number() }),
        },
        services: (ctx) => ({ tenant: ctx.tenant }),
      },
      ({ params, query, body, services }, ctx) => {
        expectTypeOf(params).toEqualTypeOf<{ id: string }>();
        expectTypeOf(query).toEqualTypeOf<Record<string, string | string[]>>();
        expectTypeOf(body).toEqualTypeOf<{ count: number }>();
        expectTypeOf(services).toEqualTypeOf<{ tenant: string }>();
        expectTypeOf(ctx.tenant).toEqualTypeOf<string>();
      },
    );
    bsb.route({}, ({ body, services }) => {
      expectTypeOf(body).toEqualTypeOf<undefined>();
      expectTypeOf(services).toEqualTypeOf<undefined>();
    });
    bsb.action(
      {
        input: v.object({ sent: v.boolean() }),
        permissionFor: (input, { tenant }) => {
          expectTypeOf(input).toEqualTypeOf<{ sent: boolean }>();
          expectTypeOf(tenant).toEqualTypeOf<string | undefined>();

          return input.sent ? "approve" : "write";
        },
      },
      () => undefined,
    );

    expectTypeOf(bsb.require({ requireTenant: true }))
      .resolves.toHaveProperty("tenant")
      .toEqualTypeOf<string>();
  });

  it("types bsb.cached tables by the schema", () => {
    void bsb.cached({ tables: ["customers"], id: "c1" });
    // @ts-expect-error not a table
    void bsb.cached({ tables: ["nope"] });
  });
});

describe("ActionInputOf", () => {
  it("drops FormData from a schema action's input", () => {
    const save = bsb.action(
      { input: v.object({ id: v.string() }) },
      () => "saved" as const,
    );

    expectTypeOf<ActionInputOf<Parameters<typeof save>[0]>>().toEqualTypeOf<{
      id: string;
    }>();
    expectTypeOf<ActionInputOf<FormData>>().toEqualTypeOf<FormData>();
  });
});

describe("betterSupabase.buckets() in Next.js", () => {
  const logos = defineBucket({ id: "logos", path: "{userId}/logo.webp" });
  const withBuckets = createNext(createSupabase(schema).buckets({ logos }));

  type Logos = BucketClient<"{userId}/logo.webp", "logos">;

  it("types db.$buckets in actions and on the context", () => {
    withBuckets.action({}, (_input, ctx) => {
      expectTypeOf(ctx.db.$buckets.logos).toEqualTypeOf<Logos>();

      return null;
    });

    expectTypeOf(withBuckets.admin().$buckets.logos).toEqualTypeOf<Logos>();
    expectTypeOf(withBuckets.context()).resolves.toHaveProperty("db");
  });
});

describe("createNext(betterSupabase).context", () => {
  it("types ctx.supabase with the schema's Database", async () => {
    const { supabase } = await bsb.context();

    expectTypeOf(supabase).toEqualTypeOf<SupabaseClient<Database>>();
    expectTypeOf(supabase).not.toEqualTypeOf<SupabaseClient>();
  });
});

describe("bsb.withContext", () => {
  it("infers the extra from an async factory", () => {
    const app = bsb.withContext(async (session) => ({
      isUser: session.kind === "user",
    }));

    expectTypeOf(app.cached).returns.resolves.toHaveProperty("isUser");
    expectTypeOf(app.cached).returns.resolves.toHaveProperty("session");
  });

  it("infers the extra from a sync factory", () => {
    const app = bsb.withContext(() => ({ label: "x" }));

    expectTypeOf(app.cached).returns.resolves.toHaveProperty("label");
  });
});

describe("bsb.action mapper", () => {
  it("types the data as the mapper returns it", () => {
    const action = bsb.action(
      {},
      () => ({ id: 1 }),
      (row) => String(row.id),
    );

    expectTypeOf(action).returns.resolves.toEqualTypeOf<ActionResult<string>>();
  });
});
