import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create schema if not exists app;
create table app.companies (id uuid primary key, tenant_id uuid not null, name text not null);`;

// PGlite has no btree_gist, pg_jsonschema or pgmq; the checks here don't use
// what needs them.
const schemaOf = (modules: readonly string[]): readonly string[] =>
  renderBlocks(modules, {
    subjects: { company: { table: "app.companies", idType: "uuid" } },
  })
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

const ASSETS: LiteLayout = {
  migrations: [PRELUDE, ...schemaOf(["assets"])],
  seed: [],
};

const db = liteLayouts([ASSETS]);

// Runs body in a block with v_car, an asset of TENANT.
const check = (body: string): string => `do $$
declare
  v_car uuid;
  v_row jsonb;
  v_list jsonb;
  v_hint text;
begin
  insert into better_supabase.assets (tenant_id, kind, name, ownership)
  values ('${TENANT}', 'car', 'Van 1', 'stock')
  returning id into v_car;
${body}
end $$;`;

const fails = (statement: string, hint: string): string => `
  begin
    ${statement};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got %: %', v_hint, sqlerrm;
    end if;
  end;`;

describe("vehicles and registry reports", () => {
  it("finds a vehicle by plate in any notation and lists APKs running out", async () => {
    await db.run(
      ASSETS,
      check(`
  v_row := better_supabase.save_asset_vehicle('${TENANT}', jsonb_build_object(
    'assetId', v_car, 'plate', 'ab-12-cd', 'make', 'Ford', 'model', 'Transit', 'apkExpiresOn', '2026-12-31'));
  if v_row ->> 'plate' <> 'AB12CD' or v_row ->> 'make' <> 'Ford' then raise exception 'saved: %', v_row; end if;
  v_row := better_supabase.save_asset_vehicle('${TENANT}', jsonb_build_object('assetId', v_car, 'plate', 'AB12CD', 'colour', 'white'));
  if v_row ->> 'make' <> 'Ford' or v_row ->> 'colour' <> 'white' or v_row ->> 'apkExpiresOn' <> '2026-12-31' then
    raise exception 'merged: %', v_row;
  end if;
  v_row := better_supabase.get_asset_vehicle('${TENANT}', 'ab 12 cd');
  if v_row ->> 'assetId' <> v_car::text then raise exception 'lookup: %', v_row; end if;
  if better_supabase.get_asset_vehicle('${TENANT}', 'ZZ99ZZ') is not null then raise exception 'unknown plate'; end if;
  if jsonb_array_length(better_supabase.list_asset_vehicles('${TENANT}', '{"apkBefore": "2027-01-01"}')) <> 1
    or jsonb_array_length(better_supabase.list_asset_vehicles('${TENANT}', '{"apkBefore": "2026-06-01"}')) <> 0 then
    raise exception 'apk list';
  end if;`),
    );
  });

  it("tracks reports until the registry accepts them and moves the APK date", async () => {
    await db.run(
      ASSETS,
      check(`
  perform better_supabase.save_asset_vehicle('${TENANT}', jsonb_build_object('assetId', v_car, 'plate', 'AB12CD', 'apkExpiresOn', '2026-01-31'));
  v_row := better_supabase.record_vehicle_report('${TENANT}', jsonb_build_object(
    'assetId', v_car, 'kind', 'apk', 'performedOn', '2026-01-20'));
  if v_row ->> 'status' <> 'pending' then raise exception 'pending: %', v_row; end if;
  v_list := better_supabase.list_vehicle_reports('${TENANT}', '{"status": "pending"}');
  if jsonb_array_length(v_list) <> 1 then raise exception 'pending list: %', v_list; end if;
  v_row := better_supabase.record_vehicle_report('${TENANT}', jsonb_build_object(
    'assetId', v_car, 'kind', 'apk', 'performedOn', '2026-01-20', 'status', 'reported', 'reference', 'RDW-1', 'apkExpiresOn', '2028-01-20'));
  if v_row ->> 'status' <> 'reported' or v_row ->> 'reportedAt' is null or v_row ->> 'reference' <> 'RDW-1' then
    raise exception 'reported: %', v_row;
  end if;
  if jsonb_array_length(better_supabase.list_vehicle_reports('${TENANT}', '{"status": "pending"}')) <> 0
    or jsonb_array_length(better_supabase.list_vehicle_reports('${TENANT}', '{"kind": "apk"}')) <> 1 then
    raise exception 'one row per inspection';
  end if;
  if better_supabase.get_asset_vehicle('${TENANT}', 'AB12CD') ->> 'apkExpiresOn' <> '2028-01-20' then
    raise exception 'apk date not moved';
  end if;`),
    );
  });

  it("refuses bad plates, kinds, unknown assets and a plate used twice", async () => {
    await db.run(
      ASSETS,
      check(`
  ${fails(`perform better_supabase.save_asset_vehicle('${TENANT}', jsonb_build_object('assetId', v_car, 'plate', 'TOO-LONG-PLATE'))`, "ASSETS_VEHICLE_INVALID")}
  ${fails(`perform better_supabase.save_asset_vehicle('${TENANT}', jsonb_build_object('assetId', gen_random_uuid(), 'plate', 'AB12CD'))`, "ASSETS_NOT_FOUND")}
  ${fails(`perform better_supabase.record_vehicle_report('${TENANT}', jsonb_build_object('assetId', v_car, 'kind', 'mot', 'performedOn', '2026-01-01'))`, "ASSETS_VEHICLE_INVALID")}
  perform better_supabase.save_asset_vehicle('${TENANT}', jsonb_build_object('assetId', v_car, 'plate', 'AB12CD'));
  insert into better_supabase.assets (tenant_id, kind, name, ownership) values ('${TENANT}', 'car', 'Van 2', 'stock');
  ${fails(`perform better_supabase.save_asset_vehicle('${TENANT}', jsonb_build_object('assetId', (select id from better_supabase.assets where name = 'Van 2'), 'plate', 'ab-12-cd'))`, "ASSETS_VEHICLE_PLATE_TAKEN")}`),
    );
  });
});
