import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const TENANT = "00000000-0000-4000-8000-000000000001";

const BLOCKS: AnyBlocksConfig = {
  imports: {
    tables: { chunks: "public.import_batches" },
    columns: {
      chunks: { run: "import_run_id", items: "payload", status: "state" },
    },
    options: {
      pulls: "cursor",
      targets: {
        customer: { subjectType: "customer", write: "public.import_customer" },
      },
    },
  },
};

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text), 'hex') $$;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create schema if not exists realtime;
create or replace function realtime.send(payload jsonb, event text, topic text, private boolean default true)
returns void language sql as $$ select $$;
`;

const APP = `
create table public.import_batches (
  import_run_id uuid not null,
  tenant_id uuid not null,
  entity text not null,
  chunk integer not null,
  payload jsonb,
  state text not null default 'pending',
  result jsonb,
  claimed_at timestamptz,
  done_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (import_run_id, entity, chunk)
);
create table public.customers (id uuid primary key default gen_random_uuid(), name text not null);
create function public.import_customer(run uuid, item jsonb, subject_id text) returns jsonb
language plpgsql as $$
declare v_id uuid;
begin
  if item -> 'data' ->> 'name' = 'bad' then
    raise exception 'bad customer' using hint = 'IMPORT_ITEM_INVALID';
  end if;
  insert into public.customers (name) values (item -> 'data' ->> 'name') returning id into v_id;
  return jsonb_build_object('subjectId', v_id::text);
end;
$$;
`;

const SERVICE = `
select set_config('request.jwt.claims', '{"role":"service_role"}', false);
select set_config('request.jwt.claim.role', 'service_role', false);
`;

describe("chunks in the app's table", { timeout: 60_000 }, () => {
  let connection: PgliteConnection | undefined;

  const query = async <R>(text: string, params?: unknown[]): Promise<R[]> => {
    // SAFETY: PGlite's query takes parameters; the runtime type leaves them out.
    const driver = connection?.driver as unknown as {
      query(text: string, params?: unknown[]): Promise<{ rows: unknown[] }>;
    };

    // SAFETY: each caller names the row type its statement selects.
    return (await driver.query(text, params)).rows as R[];
  };

  const start = async (source: string, dryRun: boolean): Promise<string> => {
    const [row] = await query<{ id: string }>(
      `select better_supabase.start_import_run($1::uuid, $2, $3::jsonb) ->> 'id' as id`,
      [TENANT, source, JSON.stringify({ dryRun })],
    );

    await query(`select better_supabase.mark_import_running($1::uuid)`, [
      row?.id,
    ]);

    return row?.id ?? "";
  };

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const files = renderBlocks(
      ["memberships", "permissions", "queue", "imports"],
      { modules: BLOCKS, ownTables: { "public.import_batches": "app.sql" } },
    );

    await migrateLite(connection, [
      ROLES,
      APP,
      ...files
        // PGlite has no pgmq; only enqueue_import_chunks calls the queue, at run time.
        .filter((file) => file.kind === "schema" && file.module !== "queue")
        .map((file) => file.contents),
    ]);

    for (const file of files.filter(
      (each) => each.kind === "data" && each.module !== "queue",
    )) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(SERVICE);
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("stores, dry runs and pulls through the mapped columns", async () => {
    const run = await start("mapped", true);

    await query(
      `select better_supabase.store_import_chunk($1::uuid, 'customer', 0, $2::jsonb)`,
      [run, JSON.stringify([{ key: "a", data: { name: "Ann" } }])],
    );

    const [dry] = await query<{ result: { processed: number } }>(
      `select better_supabase.process_import_dry_run($1::uuid) as result`,
      [run],
    );

    expect(dry?.result.processed).toBe(1);
    expect(
      await query(
        `select state from public.import_batches where import_run_id = $1::uuid`,
        [run],
      ),
    ).toEqual([{ state: "done" }]);

    const live = await start("pulled", false);

    const [claim] = await query<{ claim: string }>(
      `select better_supabase.claim_import_pull($1::uuid, 'pulled') ->> 'claim' as claim`,
      [TENANT],
    );

    await query(
      `select better_supabase.advance_import_pull($1::uuid, 'pulled', $2::uuid, '"p2"'::jsonb, $3::jsonb)`,
      [
        TENANT,
        claim?.claim,
        JSON.stringify({
          run: live,
          entity: "customer",
          chunk: 0,
          items: [{ key: "b", data: { name: "Bo" } }],
        }),
      ],
    );

    expect(
      await query(
        `select state, jsonb_array_length(payload) as n from public.import_batches where import_run_id = $1::uuid`,
        [live],
      ),
    ).toEqual([{ state: "pending", n: 1 }]);
  });
});
