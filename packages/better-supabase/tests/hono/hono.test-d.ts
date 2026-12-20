import { Hono } from "hono";
import * as v from "valibot";
import { describe, expectTypeOf, it } from "vitest";

import type { AuthState } from "../../src/auth/resolve.ts";
import type { HonoEnv } from "../../src/hono/index.ts";
import type { BucketClient } from "../../src/storage/index.ts";
import type { Functions, Models } from "../fixtures/generated-camel.ts";

import { createSupabase } from "../../src/core/define.ts";
import { createHono } from "../../src/hono/index.ts";
import { defineBucket } from "../../src/storage/index.ts";
import { schema } from "../fixtures/generated-camel.ts";

const Claims = v.object({ tenant_id: v.string(), user_role: v.string() });

type Claims = v.InferOutput<typeof Claims>;

describe("betterSupabase.claims(schema) in Hono", () => {
  const bsb = createHono(createSupabase(schema).claims(Claims));

  it("types the claims in c.var and the handler context", () => {
    new Hono<HonoEnv<Models, Functions, unknown, Claims>>()
      .use(bsb.middleware())
      .get(
        "/",
        bsb.handler((c, ctx) => {
          expectTypeOf(c.var.auth).toEqualTypeOf<AuthState<Claims>>();
          expectTypeOf(ctx.auth).toEqualTypeOf<AuthState<Claims>>();

          if (ctx.auth.kind === "user") {
            expectTypeOf(ctx.auth.claims.user_role).toEqualTypeOf<string>();
          }

          return null;
        }),
      );
  });

  it("keeps untyped claims for untyped definitions", () => {
    const untyped = createHono(createSupabase(schema));
    untyped.handler((_c, ctx) => {
      expectTypeOf(ctx.auth).toEqualTypeOf<AuthState>();

      return null;
    });
  });
});

describe("bsb.Env and bsb.app()", () => {
  const Profile = v.object({ display_name: v.string() });

  const bsb = createHono(
    createSupabase(schema).claims(Claims).userMetadata(Profile),
  );

  type Env = typeof bsb.Env;

  it("types c.var from the definition without repeating the generics", () => {
    expectTypeOf<Env>().toEqualTypeOf<
      HonoEnv<Models, Functions, unknown, Claims, { display_name: string }>
    >();

    bsb
      .app()
      .use(bsb.middleware())
      .get("/", (c) => {
        expectTypeOf(c.var.auth).toEqualTypeOf<
          AuthState<Claims, { display_name: string }>
        >();

        if (c.var.auth.kind === "user") {
          expectTypeOf(c.var.auth.claims.tenant_id).toEqualTypeOf<string>();
          expectTypeOf(c.var.auth.userMetadata).toEqualTypeOf<
            { display_name: string } | undefined
          >();
        }

        return c.json({});
      });

    expectTypeOf(bsb.app()).toEqualTypeOf<Hono<Env>>();
  });
});

describe("betterSupabase.buckets() in Hono", () => {
  const logos = defineBucket({ id: "logos", path: "{userId}/logo.webp" });
  const bsb = createHono(createSupabase(schema).buckets({ logos }));

  type Logos = BucketClient<"{userId}/logo.webp", "logos">;

  it("types db.$buckets in c.var, the handler context and the server", () => {
    new Hono<typeof bsb.Env>().use(bsb.middleware()).get(
      "/",
      bsb.handler((c, ctx) => {
        expectTypeOf(c.var.db.$buckets.logos).toEqualTypeOf<Logos>();
        expectTypeOf(ctx.db.$buckets.logos).toEqualTypeOf<Logos>();

        return null;
      }),
    );

    expectTypeOf(bsb.admin().$buckets.logos).toEqualTypeOf<Logos>();
  });
});
