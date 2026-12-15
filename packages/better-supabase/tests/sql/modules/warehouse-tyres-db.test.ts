import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const CAR = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

// PGlite has no btree_gist, pg_jsonschema or pgmq; the checks here don't use
// what needs them.
const schemaOf = (modules: readonly string[]): readonly string[] =>
  renderBlocks(modules)
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(
          /,\s*constraint \S+ exclude using gist \([^;]*?\)\s*where \([^)]*\)/gu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const MODULES = [
  "memberships",
  "permissions",
  "catalog",
  "ledger",
  "inventory",
  "warehouse",
];

const WAREHOUSE: LiteLayout = {
  migrations: [PRELUDE, ...schemaOf(MODULES)],
  seed: [],
};

const db = liteLayouts([WAREHOUSE]);

const fails = (call: string, hint: string): string => `begin
    ${call};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got %: %', v_hint, sqlerrm;
    end if;
  end;`;

const check = (body: string): string => `do $$
declare
  v_set jsonb;
  v_list jsonb;
  v_hint text;
begin
${body}
end $$;`;

describe("tyre hotel", () => {
  it("keeps a vehicle's sets with tread depth, storage and a swap reminder", async () => {
    await db.run(
      WAREHOUSE,
      check(`
  v_set := better_supabase.save_tyre_set('${TENANT}', jsonb_build_object(
    'assetId', '${CAR}', 'label', 'Winter 2026', 'season', 'winter', 'size', '205/55R16', 'treadDepthMm', 1.5,
    'measuredOn', '2026-10-20', 'stored', true, 'storageLabel', 'Rack 4, shelf 2', 'swapDueOn', '2026-11-01'));
  if v_set ->> 'storageLabel' <> 'Rack 4, shelf 2' or not (v_set ->> 'belowMinimum')::boolean or v_set ->> 'storedOn' is null then
    raise exception 'created: %', v_set;
  end if;
  perform better_supabase.save_tyre_set('${TENANT}', jsonb_build_object(
    'assetId', '${CAR}', 'label', 'Summer 2026', 'season', 'summer', 'treadDepthMm', 5.2, 'swapDueOn', current_date + 400));
  v_list := better_supabase.list_tyre_sets('${TENANT}', jsonb_build_object('assetId', '${CAR}'));
  if jsonb_array_length(v_list) <> 2 then raise exception 'list: %', v_list; end if;
  v_list := better_supabase.list_tyre_sets('${TENANT}', '{"stored": true}');
  if jsonb_array_length(v_list) <> 1 then raise exception 'stored: %', v_list; end if;
  update better_supabase.tyre_sets set swap_due_on = current_date + 3 where label = 'Winter 2026';
  v_list := better_supabase.list_tyre_swaps_due('${TENANT}', 7);
  if jsonb_array_length(v_list) <> 1 or v_list -> 0 ->> 'label' <> 'Winter 2026' then raise exception 'swaps due: %', v_list; end if;
  v_set := better_supabase.save_tyre_set('${TENANT}', jsonb_build_object('id', v_set ->> 'id', 'stored', false, 'swapDueOn', null));
  if v_set ->> 'storageLabel' is not null or v_set ->> 'storedOn' is not null or (v_set ->> 'stored')::boolean then
    raise exception 'taken out of storage: %', v_set;
  end if;
  if jsonb_array_length(better_supabase.list_tyre_swaps_due('${TENANT}', 7)) <> 0 then raise exception 'reminder not cleared'; end if;
  if not better_supabase.delete_tyre_set((v_set ->> 'id')::uuid) or better_supabase.delete_tyre_set((v_set ->> 'id')::uuid) then
    raise exception 'delete';
  end if;`),
    );
  });

  it("refuses a stored set without a label, a bad season and a duplicate label", async () => {
    await db.run(
      WAREHOUSE,
      check(`
  ${fails(`perform better_supabase.save_tyre_set('${TENANT}', jsonb_build_object('assetId', '${CAR}', 'label', 'A', 'season', 'winter', 'stored', true))`, "WAREHOUSE_INVALID")}
  ${fails(`perform better_supabase.save_tyre_set('${TENANT}', jsonb_build_object('assetId', '${CAR}', 'label', 'A', 'season', 'monsoon'))`, "WAREHOUSE_INVALID")}
  perform better_supabase.save_tyre_set('${TENANT}', jsonb_build_object('assetId', '${CAR}', 'label', 'A', 'season', 'summer'));
  ${fails(`perform better_supabase.save_tyre_set('${TENANT}', jsonb_build_object('assetId', '${CAR}', 'label', 'A', 'season', 'winter'))`, "WAREHOUSE_INVALID")}
  ${fails(`perform better_supabase.list_tyre_swaps_due('${TENANT}', 1000)`, "WAREHOUSE_INVALID")}`),
    );
  });
});
