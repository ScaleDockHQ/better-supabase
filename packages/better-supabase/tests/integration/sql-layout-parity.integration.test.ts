import {
  exportSqlFiles,
  extract,
  plan,
  planSchemaFiles,
  provisionCoLocatedShadow,
  renderPlanFiles,
  supabaseProfile,
} from "@supabase/pg-delta";
import { mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client, Pool } from "pg";
import { describe, expect, it } from "vitest";

import { runTasks } from "../../src/cli/commands/gen-tasks.ts";
import { runUpgrade } from "../../src/cli/commands/upgrade.ts";
import { clearRenderMemory } from "../../src/cli/sql/render-cache.ts";
import { plain } from "../../src/cli/style.ts";
import { resolveConfig } from "../../src/config/index.ts";
import { stackDbUrl } from "./stack-env.ts";

const baseDbUrl = stackDbUrl();

async function pgReachable(): Promise<boolean> {
  const client = new Client({
    connectionString: baseDbUrl,
    connectionTimeoutMillis: 1000,
  });

  try {
    await client.connect();
    await client.query("select 1");

    return true;
  } catch {
    return false;
  } finally {
    await client.end().catch(() => {});
  }
}

async function collectSqlFiles(
  dir: string,
  prefix = "",
): Promise<{ name: string; sql: string }[]> {
  const entries = await readdir(dir, { withFileTypes: true }).catch(() => []);
  const files: { name: string; sql: string }[] = [];

  for (const entry of entries.toSorted((a, b) =>
    a.name.localeCompare(b.name),
  )) {
    const full = join(dir, entry.name);
    const rel = prefix === "" ? entry.name : `${prefix}/${entry.name}`;

    if (entry.isDirectory()) {
      files.push(...(await collectSqlFiles(full, rel)));
    } else if (entry.isFile() && entry.name.endsWith(".sql")) {
      files.push({ name: rel, sql: await readFile(full, "utf-8") });
    }
  }

  return files;
}

const AUTH_STUB_SQL = `
create schema if not exists auth;
create table if not exists auth.users (
  id uuid primary key,
  email text,
  raw_user_meta_data jsonb default '{}'::jsonb,
  raw_app_meta_data jsonb default '{}'::jsonb,
  banned_until timestamptz,
  created_at timestamptz default now()
);
create or replace function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
create or replace function auth.jwt() returns jsonb language sql stable as $$ select '{}'::jsonb $$;
create or replace function auth.role() returns text language sql stable as $$ select 'authenticated'::text $$;
grant usage on schema auth to anon, authenticated, service_role;
`;

const live = await pgReachable();

describe.skipIf(!live)("SQL flat vs structured live catalogue parity", () => {
  it("produces identical live catalogues via pg-delta exportSqlFiles and an empty layout-only diff", async () => {
    const suffix = `${String(Date.now())}_${String(Math.floor(Math.random() * 100_000))}`;
    const flatDb = `bsb_layout_flat_${suffix}`;
    const structDb = `bsb_layout_struct_${suffix}`;

    const flatRoot = await mkdtemp(join(tmpdir(), "bsb-live-flat-"));
    const structRoot = await mkdtemp(join(tmpdir(), "bsb-live-struct-"));

    const admin = new Client({ connectionString: baseDbUrl });
    await admin.connect();

    const pools: Pool[] = [];
    const shadows: { cleanup(): Promise<void> }[] = [];

    const openPool = (url: string): Pool => {
      const pool = new Pool({ connectionString: url });
      pools.push(pool);

      return pool;
    };

    const makeShadow = async (targetUrl: string): Promise<Pool> => {
      const shadow = await provisionCoLocatedShadow(targetUrl);
      shadows.push(shadow);

      return openPool(shadow.url);
    };

    try {
      const flatTarget = await provisionCoLocatedShadow(baseDbUrl, {
        uniqueSuffix: `flat_${suffix}`,
      });

      shadows.push(flatTarget);

      const structTarget = await provisionCoLocatedShadow(baseDbUrl, {
        uniqueSuffix: `struct_${suffix}`,
      });

      shadows.push(structTarget);

      const flatUrl = flatTarget.url;
      const structUrl = structTarget.url;

      for (const targetUrl of [flatUrl, structUrl]) {
        const client = new Client({ connectionString: targetUrl });
        await client.connect();

        try {
          await client.query(AUTH_STUB_SQL);
        } finally {
          await client.end();
        }
      }

      clearRenderMemory();

      // 1. Generate flat fixture via actual CLI.
      const flatConfig = resolveConfig(
        {
          blocks: ["organizations", "profiles"],
          database: { sql: { layout: "flat" } },
        },
        flatRoot,
      );

      expect(
        (
          await runTasks(["sql"], {
            config: flatConfig,
            env: {},
            check: false,
            paint: plain,
          })
        ).code,
      ).toBe(0);

      // 2. Generate flat then convert to structured via actual CLI (`upgrade --layout structured`).
      const structConfig = resolveConfig(
        {
          blocks: ["organizations", "profiles"],
          database: { sql: { layout: "flat" } },
        },
        structRoot,
      );

      expect(
        (
          await runTasks(["sql"], {
            config: structConfig,
            env: {},
            check: false,
            paint: plain,
          })
        ).code,
      ).toBe(0);

      expect(
        (await runUpgrade(structConfig, { layout: "structured" }, plain)).code,
      ).toBe(0);

      const authStubFile = { name: "000_auth_stub.sql", sql: AUTH_STUB_SQL };

      const flatFiles = [
        authStubFile,
        ...(await collectSqlFiles(join(flatRoot, "supabase/schemas"))),
      ];

      const structFiles = [
        authStubFile,
        ...(await collectSqlFiles(join(structRoot, "supabase/schemas"))),
      ];

      expect(flatFiles.length).toBeGreaterThan(0);
      expect(structFiles.length).toBeGreaterThan(flatFiles.length);

      const flatPool = openPool(flatUrl);
      const structPool = openPool(structUrl);
      const shadowFlatPool = await makeShadow(flatUrl);
      const shadowStructPool = await makeShadow(structUrl);
      const shadowReplanPool = await makeShadow(flatUrl);

      // 3. Plan & apply flat files to flatDb and structured files to structDb via pg-delta.
      const flatPlanned = await planSchemaFiles(
        flatPool,
        shadowFlatPool,
        flatFiles,
        { profile: supabaseProfile },
      );

      const structPlanned = await planSchemaFiles(
        structPool,
        shadowStructPool,
        structFiles,
        { profile: supabaseProfile },
      );

      expect(flatPlanned.plan.actions.length).toBeGreaterThan(0);
      expect(structPlanned.plan.actions.length).toBeGreaterThan(0);

      for (const [pool, planned] of [
        [flatPool, flatPlanned.plan],
        [structPool, structPlanned.plan],
      ] as const) {
        const rendered = renderPlanFiles(planned, { allowDrops: false });

        for (const segment of rendered.files) {
          await pool.query(segment.contents);
        }
      }

      // 4. Diff the two live catalogues: layout-only conversion must yield an EMPTY diff.
      const flatExtract = await extract(flatPool);
      const structExtract = await extract(structPool);
      const flatFb = flatExtract.factBase;
      const structFb = structExtract.factBase;

      const layoutDiff = plan(flatFb, structFb, flatPlanned.planOptions);

      expect(layoutDiff.actions).toEqual([]);

      // 5. Compare exported SQL files from both live catalogues via pg-delta exportSqlFiles.
      const flatExported = exportSqlFiles(flatFb);
      const structExported = exportSqlFiles(structFb);

      expect(flatExported.length).toBeGreaterThan(0);
      expect(structExported).toEqual(flatExported);

      // 6. Planning structured files against flatDb (the layout-only diff) must be empty.
      const rePlan = await planSchemaFiles(
        flatPool,
        shadowReplanPool,
        structFiles,
        { profile: supabaseProfile },
      );

      expect(rePlan.plan.actions).toEqual([]);
    } finally {
      await Promise.all(pools.map((p) => p.end().catch(() => {})));

      for (const shadow of shadows) {
        await shadow.cleanup().catch(() => {});
      }

      await admin
        .query(
          `select pg_terminate_backend(pid) from pg_stat_activity where datname in ('${flatDb}', '${structDb}') and pid <> pg_backend_pid()`,
        )
        .catch(() => {});
      await admin.query(`drop database if exists ${flatDb}`).catch(() => {});
      await admin.query(`drop database if exists ${structDb}`).catch(() => {});
      await admin.end();
      await rm(flatRoot, { recursive: true, force: true });
      await rm(structRoot, { recursive: true, force: true });
    }
  }, 120_000);
});
