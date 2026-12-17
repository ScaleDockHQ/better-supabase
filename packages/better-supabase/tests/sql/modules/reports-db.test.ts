import { describe, expect, it } from "vitest";

import { defineReportEntity } from "../../../src/core/report-definition.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OWNER = "22222222-2222-4222-8222-222222222222";
const MEMBER = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text), 'hex') $$;
create function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

// An app table with row level security: a caller whose token names a legal
// entity sees only that entity's rows.
const APP = `
create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  legal_entity text not null,
  status text not null,
  customer text not null,
  amount numeric not null,
  issued_on date not null
);
alter table public.invoices enable row level security;
grant select on public.invoices to authenticated;
create policy invoices_read on public.invoices for select to authenticated
  using ((auth.jwt() ->> 'entity') is null or legal_entity = (auth.jwt() ->> 'entity'));
insert into public.invoices (organization_id, legal_entity, status, customer, amount, issued_on) values
  ('${TENANT}', 'nl', 'paid', 'Acme', 100, '2030-01-05'),
  ('${TENANT}', 'nl', 'paid', 'Acme', 50, '2030-01-20'),
  ('${TENANT}', 'nl', 'open', 'Bolt', 25, '2030-02-02'),
  ('${TENANT}', 'be', 'paid', 'Acme', 1000, '2030-02-10'),
  ('${TENANT}', 'be', 'open', 'Cargo', 10, '2030-02-11'),
  ('${TENANT}', 'be', 'paid', 'Zed', 1, '2030-03-01');
`;

const SEED = `
insert into auth.users (id) values ('${OWNER}'), ('${MEMBER}');
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${OWNER}', 'owner'), ('${TENANT}', '${MEMBER}', 'member');
`;

const invoices = defineReportEntity({
  key: "invoice",
  table: "invoices",
  columns: {
    legal_entity: "text",
    status: "text",
    customer: "text",
    amount: "number",
    issued_on: "date",
  },
});

const restricted = defineReportEntity({
  key: "restricted",
  table: "invoices",
  permission: "reports.manage",
  columns: { status: "text", amount: "number" },
});

const AS_OWNER = `
  perform set_config('request.jwt.claims', '{"sub":"${OWNER}","role":"authenticated","tenant_id":"${TENANT}"}', true);
  perform set_config('request.jwt.claim.sub', '${OWNER}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
`;

const AS_MEMBER_NL = `
  set local role authenticated;
  perform set_config('request.jwt.claims', '{"sub":"${MEMBER}","role":"authenticated","tenant_id":"${TENANT}","entity":"nl"}', true);
  perform set_config('request.jwt.claim.sub', '${MEMBER}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
`;

const script = (body: string): string => `
do $$
declare
  v_run jsonb;
  v_row jsonb;
  v_id uuid;
  v_dash uuid;
  v_export uuid;
  v_done jsonb;
  v_mixed uuid;
begin
${AS_OWNER}
${body}
end;
$$;
`;

const BODY = `
  v_run := better_supabase.run_report('${TENANT}', '{
    "entity": "invoice",
    "rows": [{"field": "legal_entity"}, {"field": "status"}],
    "measures": [{"agg": "count"}, {"agg": "sum", "field": "amount"}]
  }');
  assert jsonb_array_length(v_run -> 'cells') = 4, 'two groupings give four groups: ' || v_run::text;
  assert (v_run -> 'totals' ->> 'amount_sum')::numeric = 1186, 'the totals match the raw sum: ' || v_run::text;
  assert (v_run -> 'totals' ->> 'count')::integer = 6, 'the totals count every row';
  assert (select sum((c.value -> 'values' ->> 'amount_sum')::numeric) from jsonb_array_elements(v_run -> 'cells') c) = 1186, 'the groups add up to the total';

  v_run := better_supabase.run_report('${TENANT}', '{
    "entity": "invoice",
    "filter": {"type": "group", "combinator": "and", "rules": [
      {"type": "rule", "path": ["status"], "operator": "is", "value": "paid"},
      {"type": "rule", "path": ["issued_on"], "operator": "is_on_or_after", "value": "2030-02-01"}
    ]},
    "measures": [{"agg": "sum", "field": "amount"}]
  }');
  assert (v_run -> 'totals' ->> 'amount_sum')::numeric = 1001, 'a filter narrows both the cells and the totals: ' || v_run::text;

  v_run := better_supabase.run_report('${TENANT}', '{"entity":"invoice","measures":[{"agg":"count"}]}', '{"type":"rule","path":["customer"],"operator":"contains","value":"ac"}');
  assert (v_run -> 'totals' ->> 'count')::integer = 3, 'an extra filter applies on top';
  assert not (v_run ? 'empty') or v_run -> 'empty' = 'null'::jsonb, 'a run that matched rows has no empty reason: ' || v_run::text;
  v_run := better_supabase.run_report('${TENANT}', '{"entity":"invoice","measures":[{"agg":"count"}]}', '{"type":"rule","path":["status"],"operator":"is","value":"void"}');
  assert v_run ->> 'empty' = 'filtered', 'an ungrouped run the filter empties says so: ' || v_run::text;
  v_run := better_supabase.run_report('${TENANT}', '{"entity":"invoice","rows":[{"field":"status"}],"measures":[{"agg":"count"}],"filter":{"type":"rule","path":["customer"],"operator":"is","value":"Nobody"}}');
  assert jsonb_array_length(v_run -> 'cells') = 0 and v_run ->> 'empty' = 'filtered', 'a grouped run the filter empties says so: ' || v_run::text;

  begin
    perform better_supabase.run_report('${TENANT}', '{"entity":"invoice","measures":[{"agg":"sum","field":"secret"}]}');
    assert false, 'an unlisted column is refused';
  exception when sqlstate '22023' then null;
  end;
  assert better_supabase.check_report_definition('{"entity":"nope","measures":[{"agg":"count"}]}') ->> 'ok' = 'false', 'check reports a bad entity';

  v_row := better_supabase.save_report('${TENANT}', 'By entity', '{"entity":"invoice","rows":[{"field":"legal_entity"}],"measures":[{"agg":"sum","field":"amount"}]}', 'tenant');
  v_id := (v_row ->> 'id')::uuid;
  assert jsonb_array_length(better_supabase.run_saved_report(v_id) -> 'cells') = 2, 'a saved report runs';

  begin
    perform better_supabase.save_report('${TENANT}', 'By entity', '{"entity":"invoice","measures":[{"agg":"count"}]}', 'tenant', null, v_id, '2000-01-01T00:00:00Z');
    assert false, 'a stale expected_version is refused';
  exception when sqlstate 'BS409' then null;
  end;
  perform better_supabase.save_report('${TENANT}', 'By entity', '{"entity":"invoice","rows":[{"field":"legal_entity"}],"measures":[{"agg":"sum","field":"amount"}]}', 'tenant', null, v_id, (better_supabase.get_report(v_id) ->> 'updatedAt')::timestamptz);

  v_row := better_supabase.save_report_dashboard('${TENANT}', 'Finance', jsonb_build_array(
    jsonb_build_object('kind', 'table', 'reportId', v_id, 'title', 'Saved'),
    jsonb_build_object('kind', 'number', 'definition', '{"entity":"invoice","measures":[{"agg":"count"}]}'::jsonb, 'title', 'Inline')), 'tenant');
  v_dash := (v_row ->> 'id')::uuid;
  assert jsonb_array_length(better_supabase.run_report_dashboard(v_dash) -> 'panels') = 2, 'a dashboard runs each panel';

  begin
    perform better_supabase.save_report_dashboard('${TENANT}', 'Finance', '[]', 'tenant', null, v_dash, '2000-01-01T00:00:00Z');
    assert false, 'a stale expected_version is refused on a dashboard';
  exception when sqlstate 'BS409' then null;
  end;

  v_row := better_supabase.save_report_dashboard('${TENANT}', 'Mixed', jsonb_build_array(
    jsonb_build_object('kind', 'number', 'definition', '{"entity":"invoice","measures":[{"agg":"count"}]}'::jsonb),
    jsonb_build_object('kind', 'number', 'definition', '{"entity":"restricted","measures":[{"agg":"count"}]}'::jsonb)), 'tenant');
  v_mixed := (v_row ->> 'id')::uuid;

  v_row := better_supabase.request_report_export('${TENANT}', 'csv', v_id);
  v_export := (v_row ->> 'id')::uuid;
  assert v_row ->> 'status' = 'queued', 'an export starts queued';

${AS_MEMBER_NL}
  v_run := better_supabase.run_report('${TENANT}', '{"entity":"invoice","measures":[{"agg":"count"},{"agg":"sum","field":"amount"}]}');
  assert (v_run -> 'totals' ->> 'count')::integer = 3, 'row level security hides the other legal entity: ' || v_run::text;
  assert (v_run -> 'totals' ->> 'amount_sum')::numeric = 175, 'the sum covers only the visible rows';
  v_run := better_supabase.run_saved_report(v_id);
  assert jsonb_array_length(v_run -> 'cells') = 1 and (v_run -> 'cells' -> 0 -> 'values' ->> 'amount_sum')::numeric = 175, 'a saved report is limited the same way: ' || v_run::text;
  begin
    perform better_supabase.request_report_export('${TENANT}', 'csv', v_id);
    assert false, 'a member cannot export';
  exception when sqlstate '42501' then null;
  end;
  v_run := better_supabase.run_report_dashboard(v_mixed);
  assert v_run -> 'panels' -> 0 ? 'result' and (v_run -> 'panels' -> 0 -> 'result' -> 'totals' ->> 'count')::integer = 3, 'the allowed panel runs: ' || v_run::text;
  assert v_run -> 'panels' -> 1 -> 'error' ->> 'code' = 'REPORT_ENTITY_FORBIDDEN', 'the denied panel carries its error: ' || v_run::text;
  perform set_config('request.jwt.claims', '{"sub":"${MEMBER}","role":"authenticated","tenant_id":"${TENANT}","entity":"de"}', true);
  v_run := better_supabase.run_report('${TENANT}', '{"entity":"invoice","measures":[{"agg":"count"}]}', '{"type":"rule","path":["status"],"operator":"is","value":"paid"}');
  assert v_run ->> 'empty' = 'no_rows', 'a caller who sees no row at all gets no_rows, not filtered: ' || v_run::text;

  reset role;
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_done := better_supabase.run_report_export(v_export);
  assert v_done ->> 'format' = 'csv' and v_done ->> 'name' = 'By entity', 'the export runs: ' || v_done::text;
  assert (v_done -> 'result' ->> 'rowCount')::integer = 2, 'the export ran as its requester, an owner who sees both entities: ' || v_done::text;
  v_row := better_supabase.complete_report_export(v_export, 'exports/x.csv', 2);
  assert v_row ->> 'status' = 'done' and v_row ->> 'filePath' = 'exports/x.csv', 'completing stores the path';
  assert (better_supabase.run_report_export(v_export) ->> 'status') = 'done', 'a finished export is not run again';
`;

describe("reports in Postgres", { timeout: 120_000 }, () => {
  it("runs pivots as the caller and keeps row level security", async () => {
    const files = renderBlocks(
      [
        "memberships",
        "permissions",
        "organizations",
        "queue",
        "audit",
        "reports",
      ],
      {
        modules: {
          queue: { options: { backend: "table" } },
          reports: { options: { entities: [invoices, restricted] } },
        },
      },
    );

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...files
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...files
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        SEED,
        APP,
        script(BODY),
      ],
    });

    expect(stack.url).toBeTruthy();
  });
});
