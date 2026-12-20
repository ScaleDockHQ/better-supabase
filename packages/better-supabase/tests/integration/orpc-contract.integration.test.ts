import { oc } from "@orpc/contract";
import { openapi } from "@orpc/openapi";
import { OpenAPIHandler } from "@orpc/openapi/fetch";
import { implement } from "@orpc/server";
import { createClient } from "@supabase/supabase-js";
import { Hono } from "hono";
import * as v from "valibot";
import { afterAll, describe, expect, it } from "vitest";

import type { OrpcRequestContext } from "../../src/orpc/index.ts";

import { createSupabase } from "../../src/core/define.ts";
import { parseEnv } from "../../src/env/index.ts";
import { createOrpc } from "../../src/orpc/index.ts";
import { signLocalJwt } from "../../src/testing/local-key.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { stackUrl } from "./stack-env.ts";

const url = stackUrl();

const publishableKey =
  process.env["SUPABASE_PUBLISHABLE_KEY"] ??
  "sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH";

const secretKey =
  process.env["SUPABASE_SECRET_KEY"] ??
  "sb_secret_N7UND0UgjKTVK-Uodkm0Hg_xSvEMPvz";

const ACME = "00000000-0000-4000-8000-000000000001";
const OTHER = "00000000-0000-4000-8000-000000000002";
const USER = "00000000-0000-4000-8000-0000000000ff";

async function reachable(): Promise<boolean> {
  try {
    const response = await fetch(`${url}/rest/v1/`, {
      headers: { apikey: publishableKey },
      signal: AbortSignal.timeout(1000),
    });

    return response.status < 500;
  } catch {
    return false;
  }
}

const live = await reachable();

const customer = v.object({
  id: v.string(),
  name: v.string(),
  organizationId: v.string(),
});

const contract = {
  customers: {
    get: oc
      .meta(openapi({ method: "GET", path: "/customers/{id}" }))
      .input(v.object({ id: v.string() }))
      .output(customer),
    create: oc
      .meta(openapi({ method: "POST", path: "/customers", successStatus: 201 }))
      .input(v.object({ name: v.string(), organizationId: v.string() }))
      .output(customer),
  },
};

describe.skipIf(!live)(
  "a contract-first oRPC router against the local stack",
  () => {
    const betterSupabase = createSupabase(schema);

    const env = parseEnv({
      SUPABASE_URL: url,
      SUPABASE_PUBLISHABLE_KEY: publishableKey,
    }).env!;

    const bsb = createOrpc(betterSupabase, { env });

    const os = implement(contract)
      .$context<OrpcRequestContext>()
      .use(bsb.middleware());

    const select = ["id", "name", "organizationId"] as const;

    const router = os.router({
      customers: {
        get: os.customers.get.handler(({ context, input }) =>
          bsb.unwrap(context.db.customers.get(input.id, { select })),
        ),
        create: os.customers.create.handler(({ context, input }) =>
          bsb.unwrap(context.db.customers.create(input, { select })),
        ),
      },
    });

    const handle = bsb.fetchHandler(new OpenAPIHandler(router), {
      prefix: "/api",
    });

    const app = new Hono().all("/api/*", (c) => handle(c.req.raw));

    const admin = betterSupabase.connect(
      createClient(url, secretKey, { auth: { persistSession: false } }),
    );

    const created: string[] = [];

    afterAll(async () => {
      if (created.length > 0) {
        await admin.customers.delete({ where: { id: { in: created } } });
      }
    });

    const call = async (
      organizationId: string,
      path: string,
      body?: Record<string, string>,
    ) =>
      app.request(path, {
        method: body ? "POST" : "GET",
        headers: {
          authorization: `Bearer ${await signLocalJwt({ sub: USER, tenant_id: organizationId })}`,
          ...(body ? { "content-type": "application/json" } : {}),
        },
        ...(body ? { body: JSON.stringify(body) } : {}),
      });

    it("creates and reads as the caller, and maps RLS denials", async () => {
      const name = `oRPC contract ${String(Date.now())}`;

      const create = await call(ACME, "/api/customers", {
        name,
        organizationId: ACME,
      });

      expect(create.status).toBe(201);

      const row = (await create.json()) as { id: string };
      created.push(row.id);

      const found = await call(ACME, `/api/customers/${row.id}`);

      expect(await found.json()).toEqual({
        id: row.id,
        name,
        organizationId: ACME,
      });

      // fetchHandler answers RFC 9457 Problem Details, not oRPC's error body.
      const hidden = await call(OTHER, `/api/customers/${row.id}`);

      expect(hidden.status).toBe(404);
      expect(hidden.headers.get("content-type")).toContain(
        "application/problem+json",
      );
      expect(await hidden.json()).toMatchObject({
        status: 404,
        title: "Not Found",
        kind: "not_found",
      });

      const denied = await call(OTHER, "/api/customers", {
        name,
        organizationId: ACME,
      });

      expect(denied.status).toBe(403);
      expect(await denied.json()).toMatchObject({
        status: 403,
        title: "Forbidden",
        kind: "forbidden",
      });
    });
  },
);
