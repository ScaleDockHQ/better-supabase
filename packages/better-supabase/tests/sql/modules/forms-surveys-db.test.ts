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
create schema if not exists extensions;
-- PGlite has no pg_jsonschema: every answer passes the schema check here, so
-- the checks below cover the survey logic and not JSON Schema validation.
create or replace function extensions.jsonschema_validation_errors(schema json, instance json)
returns text[] language sql immutable as $$ select '{}'::text[] $$;`;

// Everyone may do everything: these checks are about surveys, not access.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;`;

const schemaOf = (modules: readonly string[]): readonly string[] =>
  renderBlocks(modules)
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const FORMS: LiteLayout = {
  migrations: [
    PRELUDE,
    ...schemaOf(["memberships", "permissions", "jsonb-schemas", "forms"]),
    ALLOW,
  ],
  seed: [],
};

const db = liteLayouts([FORMS]);

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const DEFINITION = `jsonb_build_object(
  'timeLimit', 600,
  'scoring', jsonb_build_object('passMark', 50),
  'steps', jsonb_build_array(jsonb_build_object('key', 'main', 'fields', jsonb_build_array(
    jsonb_build_object('key', 'food', 'label', 'Food', 'type', 'scale', 'correct', 4),
    jsonb_build_object('key', 'color', 'label', 'Colour', 'type', 'option', 'correct', 'red',
      'options', jsonb_build_array(jsonb_build_object('value', 'red', 'label', 'Red'), jsonb_build_object('value', 'blue', 'label', 'Blue'))),
    jsonb_build_object('key', 'extras', 'label', 'Extras', 'type', 'multi',
      'options', jsonb_build_array(jsonb_build_object('value', 'a', 'label', 'A'), jsonb_build_object('value', 'b', 'label', 'B'))),
    jsonb_build_object('key', 'grid', 'label', 'Grid', 'type', 'matrix',
      'rows', jsonb_build_array(jsonb_build_object('value', 'staff', 'label', 'Staff'), jsonb_build_object('value', 'room', 'label', 'Room')),
      'options', jsonb_build_array(jsonb_build_object('value', 'good', 'label', 'Good'), jsonb_build_object('value', 'bad', 'label', 'Bad'))),
    jsonb_build_object('key', 'note', 'label', 'Note', 'type', 'text')))))`;

const check = (body: string): string => `do $$
declare
  v_form jsonb;
  v_form_id uuid;
  v_draft jsonb;
  v_result jsonb;
  v_hint text;
begin
  ${SERVICE}
  v_form := better_supabase.create_form('${TENANT}', 'survey', 'Survey');
  v_form_id := (v_form ->> 'id')::uuid;
  perform better_supabase.publish_form_version(v_form_id, ${DEFINITION});
${body}
end $$;`;

describe("surveys in Postgres", () => {
  it("keeps the time limit and the answer key out of the stored definition", async () => {
    await db.run(
      FORMS,
      check(`
  v_result := better_supabase.get_form(v_form_id);
  if (select (x.definition ->> 'timeLimit') from better_supabase.form_versions x where x.form_id = v_form_id) <> '600' then
    raise exception 'time limit lost';
  end if;
  if (select x.definition::text like '%"correct"%' from better_supabase.form_versions x where x.form_id = v_form_id) then
    raise exception 'answer key stored with the definition';
  end if;
  if (select x.schema -> 'properties' -> 'food' ->> 'maximum' from better_supabase.form_versions x where x.form_id = v_form_id) <> '5' then
    raise exception 'scale schema %', (select x.schema from better_supabase.form_versions x where x.form_id = v_form_id);
  end if;
  if (select jsonb_typeof(x.schema -> 'properties' -> 'grid' -> 'properties' -> 'staff') from better_supabase.form_versions x where x.form_id = v_form_id) <> 'object' then
    raise exception 'matrix schema';
  end if;`),
    );
  });

  it("refuses a timed submission that was not started or ran over", async () => {
    await db.run(
      FORMS,
      check(`
  begin
    perform better_supabase.submit_form(v_form_id, '{"food": 4}'::jsonb);
    raise exception 'submitted a timed form without starting it';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'FORM_TIME_NOT_STARTED' then raise; end if;
  end;
  v_draft := better_supabase.submit_form(v_form_id, '{}'::jsonb, null, null, null, true);
  v_result := better_supabase.submit_form(v_form_id, '{"food": 4, "color": "red"}'::jsonb, null, null, (v_draft ->> 'id')::uuid, false);
  if v_result ->> 'status' <> 'submitted' or (v_result ->> 'score')::numeric <> 2 or (v_result ->> 'passed') <> 'true' then
    raise exception 'timed submit %', v_result;
  end if;
  v_draft := better_supabase.submit_form(v_form_id, '{}'::jsonb, null, null, null, true);
  update better_supabase.form_submissions set created_at = now() - interval '20 minutes' where id = (v_draft ->> 'id')::uuid;
  begin
    perform better_supabase.submit_form(v_form_id, '{"food": 4}'::jsonb, null, null, (v_draft ->> 'id')::uuid, false);
    raise exception 'submitted after the time limit';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'FORM_TIME_EXPIRED' then raise; end if;
  end;`),
    );
  });

  it("aggregates the answers per field", async () => {
    await db.run(
      FORMS,
      check(`
  perform better_supabase.submit_form(v_form_id, jsonb_build_object('food', 4, 'color', 'red', 'extras', jsonb_build_array('a', 'b'),
    'grid', jsonb_build_object('staff', 'good', 'room', 'bad'), 'note', 'fine'), null, null,
    (better_supabase.submit_form(v_form_id, '{}'::jsonb, null, null, null, true) ->> 'id')::uuid, false);
  perform better_supabase.submit_form(v_form_id, jsonb_build_object('food', 2, 'color', 'blue', 'extras', jsonb_build_array('a'),
    'grid', jsonb_build_object('staff', 'good', 'room', 'good')), null, null,
    (better_supabase.submit_form(v_form_id, '{}'::jsonb, null, null, null, true) ->> 'id')::uuid, false);
  v_result := better_supabase.form_results(v_form_id);
  if v_result ->> 'submissions' <> '2' or v_result ->> 'passed' <> '1' or (v_result ->> 'averagePercent')::numeric <> 50 then
    raise exception 'totals %', v_result;
  end if;
  if v_result -> 'fields' -> 0 -> 'counts' <> '{"2": 1, "4": 1}'::jsonb
    or (v_result -> 'fields' -> 0 ->> 'average')::numeric <> 3 or v_result -> 'fields' -> 0 ->> 'min' <> '2' then
    raise exception 'scale %', v_result -> 'fields' -> 0;
  end if;
  if v_result -> 'fields' -> 1 -> 'counts' <> '{"red": 1, "blue": 1}'::jsonb then
    raise exception 'option %', v_result -> 'fields' -> 1;
  end if;
  if v_result -> 'fields' -> 2 -> 'counts' <> '{"a": 2, "b": 1}'::jsonb then
    raise exception 'multi %', v_result -> 'fields' -> 2;
  end if;
  if v_result -> 'fields' -> 3 -> 'rows' <> '{"staff": {"good": 2}, "room": {"bad": 1, "good": 1}}'::jsonb then
    raise exception 'matrix %', v_result -> 'fields' -> 3;
  end if;
  if (v_result -> 'fields' -> 4 ->> 'responses') <> '1' or v_result -> 'fields' -> 4 ? 'counts' then
    raise exception 'text %', v_result -> 'fields' -> 4;
  end if;
  v_result := better_supabase.form_results(v_form_id, now() + interval '1 day');
  if v_result ->> 'submissions' <> '0' then raise exception 'since %', v_result; end if;`),
    );
  });
});
