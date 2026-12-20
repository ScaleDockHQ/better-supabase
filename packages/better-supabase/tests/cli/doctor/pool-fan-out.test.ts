import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { POOL_FAN_OUT_RULES } from "../../../src/cli/doctor/pool-fan-out.ts";
import { supabaseConfigFromText } from "../../../src/cli/supabase-config.ts";

const rule = POOL_FAN_OUT_RULES.find((each) => each.code === "BS249")!;

function context(
  config: string | undefined,
  sources: Readonly<Record<string, string>> = {},
  file = "supabase/config.toml",
): DoctorContext {
  // SAFETY: BS249 reads only configToml and sources from the context.
  return {
    configToml:
      config === undefined ? undefined : supabaseConfigFromText(config, file),
    sources: Object.entries(sources).map(([path, text]) => ({ path, text })),
  } as never;
}

const check = async (ctx: DoctorContext) => rule.check(ctx);

describe("BS249 PostgREST pool smaller than the fan-out", () => {
  it("is silent when the pool size is not configured", async () => {
    expect(await check(context(undefined))).toEqual([]);
    expect(await check(context("[api]\nmax_rows = 1000\n"))).toEqual([]);
    expect(
      await check(context('[api]\ndb_pool = "env(PGRST_POOL)"\n')),
    ).toEqual([]);
  });

  it("compares the pool with the default limit of 8", async () => {
    const findings = await check(context("[api]\ndb_pool = 4\n"));

    expect(findings).toHaveLength(1);
    expect(findings[0]).toMatchObject({
      target: "api.db_pool",
      location: { file: "supabase/config.toml", line: 2 },
    });
    expect(findings[0]?.message).toContain("db_pool` is 4");
    expect(findings[0]?.message).toContain("the default of 8");

    expect(await check(context("[api]\ndb_pool = 8\n"))).toEqual([]);
    expect(await check(context("[api]\ndb_pool = 20\n"))).toEqual([]);
  });

  it("reads the limit from createServer, createNext and createSupabase", async () => {
    const server = {
      "src/server.ts":
        "export const server = createServer(betterSupabase, { db: { concurrency: 12, timeout: 5000 } });\n",
    };

    const [found] = await check(context("[api]\ndb_pool = 10\n", server));

    expect(found?.message).toContain(
      "`db.concurrency` is 12 in src/server.ts:1",
    );

    expect(
      await check(
        context("[api]\ndb_pool = 10\n", {
          "lib/bsb.ts":
            "export const bsb = createNext(betterSupabase, { db: { concurrency: 6 } });\n",
        }),
      ),
    ).toEqual([]);

    const [definition] = await check(
      context("[api]\ndb_pool = 10\n", {
        "lib/schema.ts":
          "export const betterSupabase = createSupabase(schema, { concurrency: 16 });\n",
      }),
    );

    expect(definition?.message).toContain(
      "`concurrency` is 16 in lib/schema.ts:1",
    );
  });

  it("lets the server option replace the definition's", async () => {
    expect(
      await check(
        context("[api]\ndb_pool = 10\n", {
          "lib/schema.ts":
            "export const betterSupabase = createSupabase(schema, { concurrency: 16 });\n",
          "lib/server.ts":
            "export const server = createServer(betterSupabase, { db: { concurrency: 4 } });\n",
        }),
      ),
    ).toEqual([]);
  });

  it("reports a limit turned off", async () => {
    const [found] = await check(
      context("[api]\ndb_pool = 10\n", {
        "src/server.ts":
          "export const server = createServer(betterSupabase, { db: { concurrency: Infinity } });\n",
      }),
    );

    expect(found?.message).toContain("turns the limit off");
  });

  it("is silent when the limit is not a literal", async () => {
    expect(
      await check(
        context("[api]\ndb_pool = 2\n", {
          "src/server.ts":
            "export const server = createServer(betterSupabase, { db: { concurrency: env.LIMIT } });\n",
        }),
      ),
    ).toEqual([]);
  });

  it("reads config.jsonc", async () => {
    const findings = await check(
      context(
        '{\n  "api": {\n    "db_pool": 2\n  }\n}\n',
        {},
        "supabase/config.jsonc",
      ),
    );

    expect(findings).toHaveLength(1);
    expect(findings[0]?.location).toEqual({
      file: "supabase/config.jsonc",
      line: 3,
    });
  });
});
