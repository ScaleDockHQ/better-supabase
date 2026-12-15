import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";

const SETUP = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id, role)
  values ('${TENANT}', '${ALICE}', 'member') on conflict do nothing;
`;

const strip = (sql: string): string =>
  sql
    .replaceAll(
      /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
      "",
    )
    .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, "");

const files = renderBlocks(["pipelines", "hiring"], {}).map((file) => ({
  ...file,
  contents: strip(file.contents),
}));

describe("hiring screening and retention", () => {
  it(
    "rejects on a knockout answer, lists overdue stages and erases expired applications",
    { timeout: 120_000 },
    async () => {
      await using stack = await liteStack({
        driver: "pglite",
        migrations: [
          SETUP,
          ...files.filter((f) => f.kind === "schema").map((f) => f.contents),
        ],
        seed: [
          ...files.filter((f) => f.kind === "data").map((f) => f.contents),
          ALLOW,
          `do $$
declare
  v_job uuid;
  v_pipeline uuid;
  v_applied uuid;
  v_pass jsonb;
  v_fail jsonb;
  v_questions jsonb;
  v_result jsonb;
  v_late jsonb;
  v_due jsonb;
  v_erased integer;
begin
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  v_job := (better_supabase.upsert_job('${TENANT}', null, '{"title":"Mechanic","status":"open"}'::jsonb) ->> 'id')::uuid;
  v_questions := better_supabase.save_knockout_questions(v_job,
    '[{"question":"Do you hold a driving licence?","accepted":["yes"]},{"question":"Years of experience","accepted":[2,3,4,5]}]'::jsonb);
  if jsonb_array_length(v_questions) <> 2 then raise exception 'two questions: %', v_questions; end if;
  insert into better_supabase.pipelines (tenant_id, subject_type, scope_id, key, name, is_default)
    values ('${TENANT}', 'application', v_job::text, 'hiring', 'Hiring', true) returning id into v_pipeline;
  insert into better_supabase.pipeline_stages (tenant_id, pipeline_id, key, name, rank, category, outcome, rotting_after_days)
    values ('${TENANT}', v_pipeline, 'applied', 'Applied', 'A', 'active', 'open', 3) returning id into v_applied;
  insert into better_supabase.pipeline_stages (tenant_id, pipeline_id, key, name, rank, category, outcome)
    values ('${TENANT}', v_pipeline, 'rejected', 'Rejected', 'Z', 'rejected', 'failure');
  insert into better_supabase.applications (tenant_id, job_id, candidate_type, candidate_id, pipeline_id, stage_id, stage_entered_at)
    values ('${TENANT}', v_job, 'person', 'p1', v_pipeline, v_applied, now()) returning to_jsonb(applications.*) into v_pass;
  insert into better_supabase.applications (tenant_id, job_id, candidate_type, candidate_id, pipeline_id, stage_id, stage_entered_at)
    values ('${TENANT}', v_job, 'person', 'p2', v_pipeline, v_applied, now()) returning to_jsonb(applications.*) into v_fail;
  v_result := better_supabase.answer_knockout_questions((v_pass ->> 'id')::uuid,
    jsonb_build_object(v_questions -> 0 ->> 'id', 'yes', v_questions -> 1 ->> 'id', 3));
  if (v_result ->> 'passed')::boolean is not true then raise exception 'passes: %', v_result; end if;
  v_result := better_supabase.answer_knockout_questions((v_fail ->> 'id')::uuid,
    jsonb_build_object(v_questions -> 0 ->> 'id', 'no'));
  if (v_result ->> 'passed')::boolean or jsonb_array_length(v_result -> 'failed') <> 2 then
    raise exception 'a wrong and a missing answer fail: %', v_result;
  end if;
  if v_result -> 'application' ->> 'state' <> 'rejected' then raise exception 'rejected: %', v_result; end if;

  update better_supabase.applications set stage_entered_at = now() - interval '5 days' where id = (v_pass ->> 'id')::uuid;
  v_late := better_supabase.overdue_applications('${TENANT}');
  if jsonb_array_length(v_late) <> 1 or (v_late -> 0 ->> 'overdueDays')::integer <> 2 then
    raise exception 'one overdue application, two days late: %', v_late;
  end if;
  update better_supabase.pipeline_stages set rotting_after_days = null where id = v_applied;
  if jsonb_array_length(better_supabase.overdue_applications('${TENANT}')) <> 0 then raise exception 'limit removed'; end if;

  if jsonb_array_length(better_supabase.applications_due_for_retention('${TENANT}', 1, 0)) <> 0 then
    raise exception 'kept for a day after closing';
  end if;
  v_due := better_supabase.applications_due_for_retention('${TENANT}', 1, 7);
  if jsonb_array_length(v_due) <> 1 or (v_due -> 0 ->> 'expired')::boolean then raise exception 'one due soon: %', v_due; end if;
  perform better_supabase.set_application_retention((v_fail ->> 'id')::uuid, now() + interval '1 year', true);
  v_erased := better_supabase.erase_expired_applications('${TENANT}');
  if v_erased <> 0 then raise exception 'consent keeps it: %', v_erased; end if;
  update better_supabase.application_retention set retain_until = now() - interval '1 day';
  v_erased := better_supabase.erase_expired_applications('${TENANT}');
  if v_erased <> 1 then raise exception 'erases the expired one: %', v_erased; end if;
  if not exists (select 1 from better_supabase.applications where id = (v_pass ->> 'id')::uuid) then
    raise exception 'an active application stays';
  end if;
end $$;`,
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
