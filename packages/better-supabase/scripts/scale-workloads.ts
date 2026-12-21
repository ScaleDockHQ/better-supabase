import { createClient } from "@supabase/supabase-js";
import { createSupabase, defineSchema } from "better-supabase";
import { signLocalJwt } from "better-supabase/testing";
import { once } from "node:events";
import { createServer } from "node:http";
import * as v from "valibot";

import type { Path, Workload } from "./scale-run.ts";
import type { CustomerPlan } from "./seed-scale-plan.ts";

import {
  createDurableCache,
  durableCacheKey,
  memoryDurableCacheStore,
} from "../src/core/durable-cache.ts";
import { schema } from "../tests/fixtures/generated-camel.ts";
import { BATCH, PAGE, pageBounds } from "./scale-run.ts";
import {
  BENCH_USER,
  benchCustomer,
  benchName,
  benchTenant,
} from "./seed-scale-plan.ts";

const bsb = createSupabase(schema);

// The opt-in benchmark RPC is absent from the standard generated fixture.
type SearchFunctions = {
  search_customer_names: {
    Args: { tenant: string; term: string; page_size: number };
    Returns: {
      id: string;
      organizationId: string;
      name: string;
      status: string;
    }[];
  };
};

const searchDb = createSupabase(
  defineSchema<Record<never, never>, unknown, SearchFunctions>(schema.meta),
);

const select = ["id", "organizationId", "name", "status"] as const;
const fields = "id,organizationId:organization_id,name,status";
const orderBy = [{ name: "asc" }, { id: "asc" }] as const;
const timeout = 12_000;

interface Caller {
  readonly api: string;
  readonly key: string;
  readonly token: string;
  readonly tenant: number;
  readonly plan: CustomerPlan;
}

function client({ api, key, token }: Caller) {
  return createClient(api, key, {
    accessToken: () => Promise.resolve(token),
    global: {
      fetch: (url, init) =>
        fetch(url, {
          ...init,
          redirect: "error",
          signal: AbortSignal.timeout(timeout),
        }),
    },
  });
}

function operations(
  caller: Caller,
  path: Path,
  workload: Workload,
  indexed: boolean,
) {
  const { tenant, plan } = caller;
  const organizationId = benchTenant(tenant);
  const { base, anchor, offset } = pageBounds(plan, tenant);
  const direct = path === "postgrest";
  const cache = createDurableCache({ store: memoryDurableCacheStore() });
  let supabase: ReturnType<typeof client> | undefined;

  async function issue(n: number) {
    supabase ??= client(caller);
    const connection = supabase;
    const raw = () => connection.from("customers");
    const repository = () => bsb.connect(connection).customers;
    const where = { organizationId };

    if (workload === "count") {
      if (!direct) {
        return repository().count({ where, mode: "exact" }).orThrow();
      }

      return (
        await raw()
          .select("*", { count: "exact", head: true })
          .eq("organization_id", organizationId)
          .throwOnError()
      ).count;
    }

    if (workload === "mixed" && n % 5 === 0) {
      const id = benchCustomer(base + 1 + (n % plan.perTenant));
      const status = n % 2 === 0 ? "active" : "lead";

      if (direct) {
        return (
          await raw()
            .update({ status })
            .eq("id", id)
            .select(fields)
            .throwOnError()
        ).data;
      }

      return [await repository().update(id, { status }, { select }).orThrow()];
    }

    if (workload === "batch") {
      const rows = Array.from({ length: BATCH }, (_, i) => {
        const number =
          base + (n % Math.floor(plan.perTenant / BATCH)) * BATCH + i + 1;

        return {
          id: benchCustomer(number),
          organizationId,
          name: benchName(number),
          status: "active" as const,
        };
      });

      if (direct) {
        return (
          await raw()
            .upsert(
              rows.map(({ organizationId: org, ...row }) => ({
                ...row,
                organization_id: org,
              })),
              { onConflict: "id", defaultToNull: false },
            )
            .select(fields)
            .throwOnError()
        ).data;
      }

      return repository().upsert(rows, { select }).orThrow();
    }

    const skip = workload === "offset" ? offset : 0;
    const name = benchName(anchor);

    if (indexed && workload === "search") {
      const args = { tenant: organizationId, term: name, page_size: PAGE };

      if (direct) {
        const data: unknown = (
          await connection.rpc("search_customer_names", args).throwOnError()
        ).data;

        return data;
      }

      return searchDb
        .connect(connection)
        .$rpc("search_customer_names", args)
        .orThrow();
    }

    if (direct) {
      const query = raw().select(fields).eq("organization_id", organizationId);

      if (workload === "deep") {
        query.gte("name", name);
      }

      if (workload === "search") {
        query.ilike("name", `%${name}%`);
      }

      return (
        await query
          .order("name")
          .order("id")
          .range(skip, skip + PAGE - 1)
          .throwOnError()
      ).data;
    }

    return repository()
      .list({
        select,
        orderBy,
        offset: skip,
        limit: PAGE,
        where:
          workload === "deep"
            ? { ...where, name: { gte: name } }
            : workload === "search"
              ? { ...where, name: { contains: name } }
              : where,
      })
      .orThrow();
  }

  return async (n: number) => {
    if (workload !== "miss") {
      return issue(n);
    }

    const name = "customer-page";

    const key = await durableCacheKey({
      name,
      args: [n],
      share: organizationId,
      version: "1",
    });

    const served = await cache.serve({
      key,
      name,
      tags: ["customers"],
      revalidate: 60,
      expire: 60,
      fill: () => issue(n),
    });

    if (served.outcome !== "miss") {
      throw new Error("Unexpected cache hit.");
    }

    return served.value;
  };
}

const payload = v.union([
  v.number(),
  v.array(v.object({ organizationId: v.string(), id: v.string() })),
]);

function verify(
  value: v.InferOutput<typeof payload>,
  caller: Caller,
  workload: Workload,
  n: number,
) {
  const org = benchTenant(caller.tenant);

  if (workload === "count") {
    if (value !== caller.plan.perTenant) {
      throw new Error("Incorrect count.");
    }

    return;
  }

  const { anchor, base, offset } = pageBounds(caller.plan, caller.tenant);
  const write = workload === "mixed" && n % 5 === 0;

  const expected =
    workload === "batch" ? BATCH : write || workload === "search" ? 1 : PAGE;

  const first =
    workload === "deep" || workload === "search"
      ? anchor
      : base + 1 + (workload === "offset" ? offset : 0);

  if (
    !Array.isArray(value) ||
    value.length !== expected ||
    value.some((row) => row.organizationId !== org) ||
    (!write && workload !== "batch" && value[0]?.id !== benchCustomer(first))
  ) {
    throw new Error("Incorrect page or tenant.");
  }
}

interface RouteServer {
  close(): void;
  clear(): void;
  worker(
    caller: Caller,
    path: Path,
    workload: Workload,
  ): (n: number) => Promise<void>;
}

// Each route is bound to one authenticated caller and one workload. No
// request supplies a database URL, tenant or row payload.
export async function routeServer(indexed = false): Promise<RouteServer> {
  const routes = new Map<string, ReturnType<typeof operations>>();

  const server = createServer((request, response) => {
    const run = routes.get(request.headers.authorization ?? "");
    const n = Number(request.url?.slice(1));

    if (!run || !Number.isSafeInteger(n) || n < 0 || n > 1024) {
      response.writeHead(404).end();

      return;
    }

    void run(n)
      .then((value) => {
        response
          .writeHead(200, { "content-type": "application/json" })
          .end(JSON.stringify(value));
      })
      .catch(() => {
        response.writeHead(500).end();
      });
  });

  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const address = v.parse(v.object({ port: v.number() }), server.address());

  return {
    close: () => {
      server.close();
    },
    clear: () => {
      routes.clear();
    },
    worker(caller: Caller, path: Path, workload: Workload) {
      const run = operations(caller, path, workload, indexed);
      const authorization = `Bearer ${crypto.randomUUID()}`;

      if (path === "http") {
        routes.set(authorization, run);
      }

      return async (n: number) => {
        if (path !== "http") {
          verify(v.parse(payload, await run(n)), caller, workload, n);

          return;
        }

        const response = await fetch(`http://127.0.0.1:${address.port}/${n}`, {
          method:
            workload === "batch" || (workload === "mixed" && n % 5 === 0)
              ? "POST"
              : "GET",
          redirect: "error",
          headers: { authorization },
          signal: AbortSignal.timeout(timeout + 1000),
        });

        if (!response.ok) {
          throw new Error(`HTTP ${response.status}`);
        }

        verify(v.parse(payload, await response.json()), caller, workload, n);
      };
    },
  };
}

export async function callers(
  plan: CustomerPlan,
  api: string,
  key: string,
): Promise<Caller[]> {
  const members: Caller[] = [];

  for (let tenant = 1; tenant <= plan.tenants; tenant += 1) {
    const token = await signLocalJwt(
      { sub: BENCH_USER, tenant_id: benchTenant(tenant), expiresIn: 7200 },
      "supabase/signing_keys.json",
    );

    members.push({ tenant, plan, api, key, token });
  }

  return members;
}
