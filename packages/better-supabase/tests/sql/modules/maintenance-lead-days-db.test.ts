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

describe("maintenance plans that open their work order ahead", () => {
  it("falls due leadDays before its date and keeps the lead on update", async () => {
    await db.run(
      MAINTENANCE,
      check(`
  v_plan := better_supabase.create_maintenance_plan('${TENANT}', jsonb_build_object(
    'title', 'Yearly service', 'kind', 'time', 'everyDays', 365, 'leadDays', 14));
  if (v_plan ->> 'leadDays')::integer <> 14 then
    raise exception 'lead days not stored: %', v_plan;
  end if;
  update better_supabase.maintenance_plans set next_due_at = now() + interval '10 days' where id = (v_plan ->> 'id')::uuid;
  v_plan := better_supabase.get_maintenance_plan((v_plan ->> 'id')::uuid);
  if not (v_plan ->> 'due')::boolean then
    raise exception 'a plan 10 days out with 14 lead days is due: %', v_plan;
  end if;
  v_plan := better_supabase.update_maintenance_plan((v_plan ->> 'id')::uuid, '{"leadDays": 7}');
  if (v_plan ->> 'due')::boolean or (v_plan ->> 'leadDays')::integer <> 7 then
    raise exception 'a plan 10 days out with 7 lead days is not due: %', v_plan;
  end if;
  v_plan := better_supabase.update_maintenance_plan((v_plan ->> 'id')::uuid, '{"title": "Renamed"}');
  if (v_plan ->> 'leadDays')::integer <> 7 then
    raise exception 'an update without leadDays changed it: %', v_plan;
  end if;
  begin
    perform better_supabase.create_maintenance_plan('${TENANT}', jsonb_build_object(
      'title', 'Too far ahead', 'kind', 'time', 'everyDays', 30, 'leadDays', 400));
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
