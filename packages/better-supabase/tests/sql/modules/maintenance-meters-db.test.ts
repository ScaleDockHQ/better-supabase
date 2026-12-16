import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ASSET = "22222222-2222-4222-8222-222222222222";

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

const isRecurrence = (file: string): boolean =>
  file.includes("function better_supabase.rrule_occurrences(");

const isMaintenance = (file: string): boolean =>
  file.includes("maintenance_plans");

// The recurrence file sorts after maintenance, whose SQL functions read its
// expander, so it installs first here.
const layoutOf = (
  modules: readonly string[],
  seed: readonly string[],
): LiteLayout => {
  const files = schemaOf([...modules, "recurrence"]);

  return {
    migrations: [
      PRELUDE,
      ...files.filter((file) => !(isRecurrence(file) || isMaintenance(file))),
      ...files.filter((file) => isRecurrence(file)),
      ...files.filter((file) => isMaintenance(file)),
    ],
    seed,
  };
};

const ALONE = layoutOf(["maintenance"], []);

const WITH_ASSETS = layoutOf(
  ["assets", "maintenance"],
  [
    `insert into better_supabase.assets (id, tenant_id, kind, name, ownership) values ('${ASSET}', '${TENANT}', 'truck', 'Truck', 'stock');`,
  ],
);

const db = liteLayouts([ALONE, WITH_ASSETS]);

const check = (body: string): string => `do $$
declare
  v_meter jsonb;
  v_id uuid;
  v_plan jsonb;
  v_list jsonb;
  v_reading uuid;
  v_hint text;
  v_count integer;
begin
${body}
end $$;`;

const refused = (call: string, hint: string): string => `
  begin
    perform ${call};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got %: %', v_hint, sqlerrm;
    end if;
  end;`;

const plan = (every: number): string => `
  v_plan := better_supabase.create_maintenance_plan('${TENANT}', jsonb_build_object(
    'title', 'Service', 'kind', 'meter', 'meterId', v_id, 'everyValue', ${String(every)}));`;

const METER = `
  v_id := (better_supabase.create_maintenance_meter('${TENANT}', 'Odometer', 'km') ->> 'id')::uuid;`;

describe("a wrong meter reading", () => {
  it("is corrected, stays in the history and no longer blocks later ones", async () => {
    await db.run(
      ALONE,
      check(`${METER}
  perform better_supabase.record_meter_reading(v_id, 1000, '2026-01-01');
  perform better_supabase.record_meter_reading(v_id, 90000, '2026-01-02');
  ${refused("better_supabase.record_meter_reading(v_id, 1200, '2026-01-03')", "MAINTENANCE_INVALID")}
  v_reading := (better_supabase.list_meter_readings(v_id) -> 0 ->> 'id')::uuid;
  v_meter := better_supabase.correct_meter_reading(v_reading, 1100, 'typo');
  if v_meter ->> 'reading' <> '1100' or v_meter ->> 'total' <> '1100' then
    raise exception 'corrected: %', v_meter;
  end if;
  v_meter := better_supabase.record_meter_reading(v_id, 1200, '2026-01-03');
  if v_meter ->> 'reading' <> '1200' then
    raise exception 'recorded after: %', v_meter;
  end if;
  if jsonb_array_length(better_supabase.list_meter_readings(v_id)) <> 3
      or jsonb_array_length(better_supabase.list_meter_readings(v_id, '{"voided": true}')) <> 4 then
    raise exception 'history: %', better_supabase.list_meter_readings(v_id, '{"voided": true}');
  end if;
  ${refused("better_supabase.correct_meter_reading(v_reading, 1100, 'again')", "MAINTENANCE_METER_READING_VOIDED")}`),
    );
  });

  it("counts once when the same one is sent again", async () => {
    await db.run(
      ALONE,
      check(`${METER}
  perform better_supabase.record_meter_reading(v_id, 1000, '2026-01-01');
  perform better_supabase.record_meter_reading(v_id, 1100, '2026-01-02');
  perform better_supabase.record_meter_reading(v_id, 1000, '2026-01-01');
  if jsonb_array_length(better_supabase.list_meter_readings(v_id)) <> 2 then
    raise exception 'recorded twice';
  end if;`),
    );
  });

  it("is taken back without a new value, and needs a reason", async () => {
    await db.run(
      ALONE,
      check(`${METER}
  perform better_supabase.record_meter_reading(v_id, 1000, '2026-01-01');
  perform better_supabase.record_meter_reading(v_id, 90000, '2026-01-02');
  v_reading := (better_supabase.list_meter_readings(v_id) -> 0 ->> 'id')::uuid;
  ${refused("better_supabase.correct_meter_reading(v_reading, null, ' ')", "MAINTENANCE_INVALID")}
  v_meter := better_supabase.correct_meter_reading(v_reading, null, 'sensor spike');
  if v_meter ->> 'reading' <> '1000' or (v_meter ->> 'readAt')::timestamptz <> '2026-01-01' then
    raise exception 'taken back: %', v_meter;
  end if;`),
    );
  });

  it("keeps the order: not below the one before, not above the one after", async () => {
    await db.run(
      ALONE,
      check(`${METER}
  perform better_supabase.record_meter_reading(v_id, 1000, '2026-01-01');
  perform better_supabase.record_meter_reading(v_id, 2000, '2026-01-02');
  perform better_supabase.record_meter_reading(v_id, 3000, '2026-01-03');
  v_reading := (better_supabase.list_meter_readings(v_id) -> 1 ->> 'id')::uuid;
  ${refused("better_supabase.correct_meter_reading(v_reading, 3500, 'x')", "MAINTENANCE_INVALID")}
  ${refused("better_supabase.correct_meter_reading(v_reading, 900, 'x')", "MAINTENANCE_INVALID")}
  ${refused("better_supabase.record_meter_reading(v_id, 2500, '2026-01-01 12:00')", "MAINTENANCE_INVALID")}
  v_meter := better_supabase.record_meter_reading(v_id, 1500, '2026-01-01 12:00');
  if v_meter ->> 'reading' <> '3000' then
    raise exception 'a late reading moved the meter: %', v_meter;
  end if;`),
    );
  });

  it("moves back the plan that was done at the wrong reading", async () => {
    await db.run(
      ALONE,
      check(`${METER}
  perform better_supabase.record_meter_reading(v_id, 90000, '2026-01-02');
  ${plan(500)}
  v_reading := (better_supabase.list_meter_readings(v_id) -> 0 ->> 'id')::uuid;
  perform better_supabase.correct_meter_reading(v_reading, 900, 'typo');
  v_plan := better_supabase.get_maintenance_plan((v_plan ->> 'id')::uuid);
  if v_plan ->> 'nextDueValue' <> '1400' or (v_plan ->> 'due')::boolean then
    raise exception 'plan: %', v_plan;
  end if;`),
    );
  });
});

describe("a replaced meter", () => {
  it("goes on counting, and plans keep their place", async () => {
    await db.run(
      ALONE,
      check(`${METER}
  perform better_supabase.record_meter_reading(v_id, 100000);
  ${plan(15_000)}
  v_meter := better_supabase.replace_maintenance_meter(v_id, 'broken', 0, 104000);
  if v_meter ->> 'reading' <> '0' or v_meter ->> 'total' <> '104000' then
    raise exception 'replaced: %', v_meter;
  end if;
  v_plan := better_supabase.get_maintenance_plan((v_plan ->> 'id')::uuid);
  if v_plan ->> 'nextDueValue' <> '11000' or (v_plan ->> 'due')::boolean then
    raise exception 'plan after the swap: %', v_plan;
  end if;
  perform better_supabase.record_meter_reading(v_id, 11000, now() + interval '1 day');
  v_plan := better_supabase.get_maintenance_plan((v_plan ->> 'id')::uuid);
  if not (v_plan ->> 'due')::boolean then
    raise exception 'plan is due at 115,000 in total: %', v_plan;
  end if;
  v_meter := better_supabase.replace_maintenance_meter(v_id, 'used part', 50000, null, now() + interval '2 days');
  if v_meter ->> 'reading' <> '50000' or v_meter ->> 'total' <> '115000' then
    raise exception 'replaced by a higher one: %', v_meter;
  end if;
  ${refused("better_supabase.replace_maintenance_meter(v_id, '')", "MAINTENANCE_INVALID")}
  ${refused("better_supabase.replace_maintenance_meter(v_id, 'x', 0, 10)", "MAINTENANCE_INVALID")}`),
    );
  });
});

describe("a meter on an asset", () => {
  const meter = `
  v_meter := better_supabase.create_maintenance_meter('${TENANT}', 'Odometer', 'km', '${ASSET}');
  v_id := (v_meter ->> 'id')::uuid;`;

  it("starts from the asset's readings and follows its later ones", async () => {
    await db.run(
      WITH_ASSETS,
      check(`
  insert into better_supabase.asset_meter_readings (tenant_id, asset_id, unit, value, read_at)
  values ('${TENANT}', '${ASSET}', 'km', 340000, '2026-01-01'), ('${TENANT}', '${ASSET}', 'h', 12, '2026-01-01');${meter}
  if v_meter ->> 'reading' <> '340000' or v_meter ->> 'assetUnit' <> 'km' then
    raise exception 'start: %', v_meter;
  end if;
  ${plan(15_000)}
  if (v_plan ->> 'due')::boolean or v_plan ->> 'nextDueValue' <> '355000' then
    raise exception 'new plan: %', v_plan;
  end if;
  insert into better_supabase.asset_meter_readings (tenant_id, asset_id, unit, value, read_at)
  values ('${TENANT}', '${ASSET}', 'km', 355100, '2026-02-01');
  v_plan := better_supabase.get_maintenance_plan((v_plan ->> 'id')::uuid);
  if not (v_plan ->> 'due')::boolean or v_plan ->> 'meterReading' <> '355100' then
    raise exception 'an asset reading drives the plan: %', v_plan;
  end if;`),
    );
  });

  it("takes an imported reading and its later change", async () => {
    await db.run(
      WITH_ASSETS,
      check(`${meter}
  v_list := better_supabase.import_meter_reading(gen_random_uuid(), jsonb_build_object('tenant', '${TENANT}', 'data', jsonb_build_object(
    'assetId', '${ASSET}', 'unit', 'km', 'value', 5000, 'readAt', '2026-01-01')), null);
  if better_supabase.get_maintenance_meter(v_id) ->> 'reading' <> '5000' then
    raise exception 'imported: %', better_supabase.get_maintenance_meter(v_id);
  end if;
  perform better_supabase.import_meter_reading(gen_random_uuid(), jsonb_build_object('tenant', '${TENANT}', 'data', jsonb_build_object(
    'assetId', '${ASSET}', 'unit', 'km', 'value', 4000, 'readAt', '2026-01-01')), v_list ->> 'subjectId');
  if better_supabase.get_maintenance_meter(v_id) ->> 'reading' <> '4000' then
    raise exception 'changed: %', better_supabase.get_maintenance_meter(v_id);
  end if;`),
    );
  });

  it("writes its readings, corrections and replacements to the asset", async () => {
    await db.run(
      WITH_ASSETS,
      check(`${meter}
  perform better_supabase.record_meter_reading(v_id, 1000, '2026-01-01');
  perform better_supabase.record_meter_reading(v_id, 99000, '2026-01-02');
  v_reading := (better_supabase.list_meter_readings(v_id) -> 0 ->> 'id')::uuid;
  perform better_supabase.correct_meter_reading(v_reading, 1500, 'typo');
  v_meter := better_supabase.replace_maintenance_meter(v_id, 'broken', 0, 1600, '2026-01-03');
  select jsonb_agg(x.value order by x.read_at) into v_list from better_supabase.asset_meter_readings x;
  if v_list <> '[1000, 1500, 1600, 0]' or v_meter ->> 'total' <> '1600' then
    raise exception 'asset: %, meter: %', v_list, v_meter;
  end if;
  select count(*) into v_count from better_supabase.maintenance_meter_readings where voided_at is null;
  if v_count <> 4 then
    raise exception 'a reading was copied twice: %', v_count;
  end if;
  v_reading := (better_supabase.list_meter_readings(v_id) -> 0 ->> 'id')::uuid;
  v_meter := better_supabase.correct_meter_reading(v_reading, null, 'not replaced');
  select count(*) into v_count from better_supabase.asset_meter_readings;
  if v_count <> 3 or v_meter ->> 'reading' <> '1600' then
    raise exception 'taken back: % %', v_count, v_meter;
  end if;`),
    );
  });

  it("is the only one that follows a unit, unless told otherwise", async () => {
    await db.run(
      WITH_ASSETS,
      check(`${meter}
  v_meter := better_supabase.create_maintenance_meter('${TENANT}', 'Second', 'km', '${ASSET}');
  if v_meter ->> 'assetUnit' is not null then
    raise exception 'a second meter follows: %', v_meter;
  end if;
  ${refused("better_supabase.follow_asset_readings((v_meter ->> 'id')::uuid, 'km')", "MAINTENANCE_METER_FOLLOWED")}
  perform better_supabase.follow_asset_readings(v_id, null);
  perform better_supabase.record_meter_reading(v_id, 10);
  select count(*) into v_count from better_supabase.asset_meter_readings;
  if v_count <> 0 then
    raise exception 'a meter that stopped following wrote to the asset';
  end if;
  v_meter := better_supabase.follow_asset_readings((v_meter ->> 'id')::uuid, 'km');
  if v_meter ->> 'assetUnit' <> 'km' then
    raise exception 'follows now: %', v_meter;
  end if;`),
    );
  });

  it("keeps its history when the asset is deleted", async () => {
    await db.run(
      WITH_ASSETS,
      check(`${meter}
  perform better_supabase.record_meter_reading(v_id, 1000);
  delete from better_supabase.assets where id = '${ASSET}';
  v_meter := better_supabase.get_maintenance_meter(v_id);
  if v_meter ->> 'reading' <> '1000' or jsonb_array_length(better_supabase.list_meter_readings(v_id)) <> 1 then
    raise exception 'history lost: %', v_meter;
  end if;`),
    );
  });
});
