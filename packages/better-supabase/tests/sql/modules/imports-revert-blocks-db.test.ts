import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { withBlockSubjects } from "../../../src/config/block-subjects.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

// The import targets of the blocks themselves: their rows, batches and triggers
// have to leave a state a revert recognises.
const TENANT = "11111111-1111-4111-8111-111111111111";

const BLOCKS = ["contacts", "catalog", "assets", "outbox", "imports"];

const MODULES = {
  queue: { options: { backend: "table" } },
  imports: { options: { revert: true } },
} as const;

const PRELUDE = `
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create schema if not exists extensions;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;`;

const files = renderBlocks(BLOCKS, {
  modules: MODULES,
  subjects: withBlockSubjects({}, BLOCKS, MODULES),
});

// PGlite has no btree_gist or pg_jsonschema; nothing here uses them.
const contents = (kind: string): string[] =>
  files
    .filter((file) => file.kind === kind)
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema)[^;]*;$/gimu,
          "",
        )
        .replaceAll(
          /,\s*constraint \S+ exclude using gist \([^;]*?\)\s*where \([^)]*\)/gu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const LAYOUT: LiteLayout = {
  migrations: [PRELUDE, ...contents("schema")],
  seed: contents("data"),
};

const db = liteLayouts([LAYOUT]);

const imported = (
  batches: readonly (readonly [string, readonly Record<string, unknown>[]])[],
): string => `
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy') ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);${batches
    .map(
      ([entity, list]) => `
  v_out := better_supabase.import_upsert_batch(v_run, '${entity}', '${JSON.stringify(list)}'::jsonb);
  if jsonb_array_length(v_out -> 'errors') > 0 then raise exception 'import: %', v_out; end if;`,
    )
    .join("")}
  perform better_supabase.finish_import_run(v_run);`;

const party = (key: string, displayName: string) => ({
  key,
  data: { displayName, kind: "company", roles: ["customer"] },
});

const check = (body: string): Promise<void> =>
  db.run(
    LAYOUT,
    `do $$
declare
  v_run uuid;
  v_out jsonb;
  v_names text[];
  v_count integer;
  v_asset uuid;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);
${body}
end $$;`,
  );

const reverted = (conflicted = 0): string => `
  v_out := better_supabase.revert_import_run(v_run);
  if v_out ->> 'status' <> 'reverted' or coalesce((v_out #>> '{counts,conflicted}')::integer, 0) <> ${String(conflicted)} then
    raise exception 'revert: % %', v_out, (select jsonb_agg(jsonb_build_object('entity', entity, 'code', code, 'message', message)) from better_supabase.import_run_issues);
  end if;`;

describe("reverting the import targets of blocks", { timeout: 120_000 }, () => {
  it("removes created parties, products, assets and meter readings", async () => {
    await check(`
${imported([
  ["party", [party("p1", "Acme"), party("p2", "Beta")]],
  ["product", [{ key: "a1", data: { name: "Bolt", sku: "B-1", price: 100 } }]],
  [
    "asset",
    [{ key: "t1", data: { name: "Truck", kind: "truck", ownership: "stock" } }],
  ],
])}
${reverted()}
  if exists (select 1 from better_supabase.import_records) then
    raise exception 'keys left: %', (select jsonb_agg(entity) from better_supabase.import_records);
  end if;
  insert into better_supabase.assets (tenant_id, kind, name, ownership) values ('${TENANT}', 'truck', 'Own', 'stock') returning id into v_asset;
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy') ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);
  perform better_supabase.import_upsert_batch(v_run, 'meter_reading', jsonb_build_array(jsonb_build_object('key', 'r1',
    'data', jsonb_build_object('assetId', v_asset, 'unit', 'km', 'value', 10, 'readAt', '2026-01-01'))));
  perform better_supabase.finish_import_run(v_run);
  select count(*) into v_count from better_supabase.asset_meter_readings;
  if v_count <> 1 then raise exception 'no reading'; end if;
${reverted()}
  select count(*) into v_count from better_supabase.asset_meter_readings;
  if v_count <> 0 then raise exception 'reading left'; end if;`);
  });

  it("puts a renamed party and product back", async () => {
    await check(`
${imported([
  ["party", [party("p1", "Acme"), party("p2", "Beta")]],
  ["product", [{ key: "a1", data: { name: "Bolt", sku: "B-1", price: 100 } }]],
])}
${imported([
  ["party", [party("p1", "Acme 2"), party("p2", "Beta 2")]],
  ["product", [{ key: "a1", data: { name: "Nut", sku: "B-1", price: 100 } }]],
])}
${reverted()}
  select array_agg(name order by name) into v_names from better_supabase.companies;
  if v_names <> array['Acme', 'Beta'] then raise exception 'parties: %', v_names; end if;
  select array_agg(title) into v_names from better_supabase.products;
  if v_names <> array['Bolt'] then raise exception 'products: %', v_names; end if;`);
  });
});
