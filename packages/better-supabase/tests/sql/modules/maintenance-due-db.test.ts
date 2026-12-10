import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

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

// The recurrence file sorts after maintenance, whose SQL functions read its
// expander, so it installs first here.
const files = schemaOf(["maintenance", "recurrence"]);

const isRecurrence = (file: string): boolean =>
  file.includes("function better_supabase.rrule_occurrences(");

const isMaintenance = (file: string): boolean =>
  file.includes("maintenance_plans");

const MAINTENANCE: LiteLayout = {
  migrations: [
    PRELUDE,
    ...files.filter((file) => !(isRecurrence(file) || isMaintenance(file))),
    ...files.filter((file) => isRecurrence(file)),
    ...files.filter((file) => isMaintenance(file)),
  ],
  seed: [],
};

const db = liteLayouts([MAINTENANCE]);

// A tractor's 500-hour service that is also due once a year.
const check = (body: string): string => `do $$
declare
  v_meter uuid;
  v_plan jsonb;
  v_list jsonb;
  v_state text;
  v_hint text;
begin
  v_meter := (better_supabase.create_maintenance_meter('${TENANT}', 'Engine hours', 'h') ->> 'id')::uuid;
  perform better_supabase.record_meter_reading(v_meter, 1000);
${body}
end $$;`;

describe("maintenance plans due on days or a meter", () => {
  it("falls due on the meter before the date and lists plans due soon", async () => {
    await db.run(
      MAINTENANCE,
      check(`
  v_plan := better_supabase.create_maintenance_plan('${TENANT}', jsonb_build_object(
    'title', '500-hour service', 'kind', 'time_or_meter', 'everyDays', 365, 'meterId', v_meter, 'everyValue', 500));
  if (v_plan ->> 'due')::boolean or v_plan ->> 'nextDueValue' <> '1500' then
    raise exception 'new plan: %', v_plan;
  end if;
  perform better_supabase.record_meter_reading(v_meter, 1480);
  v_list := better_supabase.list_maintenance_plans('${TENANT}', '{"meterMargin": "20"}');
  if jsonb_array_length(v_list) <> 1 then
    raise exception 'due within 20 hours: %', v_list;
  end if;
  v_list := better_supabase.list_maintenance_plans('${TENANT}', '{"meterMargin": "10"}');
  if jsonb_array_length(v_list) <> 0 then
    raise exception 'not due within 10 hours: %', v_list;
  end if;
  v_list := better_supabase.list_maintenance_plans('${TENANT}', '{"dueWithinDays": 400}');
  if jsonb_array_length(v_list) <> 1 then
    raise exception 'due within 400 days: %', v_list;
  end if;
  perform better_supabase.record_meter_reading(v_meter, 1500);
  v_plan := better_supabase.get_maintenance_plan((v_plan ->> 'id')::uuid);
  if not (v_plan ->> 'due')::boolean then
    raise exception 'due on the meter: %', v_plan;
  end if;`),
    );
  });

  it("falls due on the date when the meter lags", async () => {
    await db.run(
      MAINTENANCE,
      check(`
  v_plan := better_supabase.create_maintenance_plan('${TENANT}', jsonb_build_object(
    'title', 'Yearly service', 'kind', 'time_or_meter', 'everyDays', 365, 'meterId', v_meter, 'everyValue', 500));
  update better_supabase.maintenance_plans set next_due_at = now() - interval '1 day' where id = (v_plan ->> 'id')::uuid;
  v_plan := better_supabase.get_maintenance_plan((v_plan ->> 'id')::uuid);
  if not (v_plan ->> 'due')::boolean then
    raise exception 'due on the date: %', v_plan;
  end if;
  begin
    perform better_supabase.create_maintenance_plan('${TENANT}', jsonb_build_object(
      'title', 'No meter', 'kind', 'time_or_meter', 'everyDays', 365));
    raise exception 'expected MAINTENANCE_INVALID';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from 'MAINTENANCE_INVALID' then
      raise exception 'expected MAINTENANCE_INVALID, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;`),
    );
  });
});
