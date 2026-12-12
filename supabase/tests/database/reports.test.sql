-- Reports: saved reports and dashboards, who sees them and who may change
-- them. Acme (…0001) has the owner …a1 and the member …a2; Globex (…0002) has
-- the owner …a3 (supabase/seed.sql). The fixture declares no report entity, so
-- the reports are inserted directly and running one stops at
-- REPORT_ENTITY_UNKNOWN once the caller's own permission check has passed.
-- Compiling and running definitions is covered by the PGlite tests in
-- packages/better-supabase/tests/sql/modules.
begin;
select plan(15);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

insert into better_supabase.reports (tenant_id, name, entity, definition, visibility, owner_id)
values
  ('00000000-0000-4000-8000-000000000001', 'Private', 'deals', '{"entity":"deals","measures":[{"key":"n","agg":"count"}]}', 'private', '00000000-0000-4000-8000-0000000000a1'),
  ('00000000-0000-4000-8000-000000000001', 'Shared', 'deals', '{"entity":"deals","measures":[{"key":"n","agg":"count"}]}', 'tenant', '00000000-0000-4000-8000-0000000000a1'),
  ('00000000-0000-4000-8000-000000000002', 'Globex', 'deals', '{"entity":"deals","measures":[{"key":"n","agg":"count"}]}', 'tenant', '00000000-0000-4000-8000-0000000000a3');
insert into ids select lower(name), id from better_supabase.reports where name in ('Private', 'Shared', 'Globex');

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select is(
  jsonb_array_length(api.list_reports('00000000-0000-4000-8000-000000000001')),
  1,
  'a member lists the shared report but not the owner''s private one'
);
select is(
  api.get_report((select id from ids where name = 'private')),
  null,
  'a private report is invisible to another member'
);
select throws_ok(
  $$select api.run_saved_report((select id from ids where name = 'private'))$$,
  'P0002',
  'no such report',
  'another member cannot run a private report'
);
select throws_ok(
  $$select api.run_saved_report((select id from ids where name = 'shared'))$$,
  '22023',
  'no report entity has this key',
  'a shared report runs as the member and passes their reports.read check'
);

insert into ids
select 'dash', (api.save_report_dashboard('00000000-0000-4000-8000-000000000001', 'Mine') ->> 'id')::uuid;

select is(
  api.get_report_dashboard((select id from ids where name = 'dash')) ->> 'visibility',
  'private',
  'a member with reports.write saves a private dashboard'
);
select throws_ok(
  $$select api.save_report_dashboard('00000000-0000-4000-8000-000000000001', 'Everyone', '[]', 'tenant')$$,
  '42501',
  null,
  'a member without reports.manage cannot share a dashboard with the organization'
);
select throws_ok(
  $$select api.save_report_dashboard('00000000-0000-4000-8000-000000000001', 'Mine', '[]', 'private', null,
    (select id from ids where name = 'dash'), '2000-01-01 00:00+00')$$,
  'BS409',
  'the dashboard changed since it was read',
  'a dashboard write with a stale expectedVersion fails with STALE_WRITE'
);
select throws_ok(
  $$select api.delete_report((select id from ids where name = 'shared'))$$,
  '42501',
  null,
  'a member cannot delete a report they do not own'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select is(
  jsonb_array_length(api.list_reports('00000000-0000-4000-8000-000000000001')),
  2,
  'the owner lists their private and shared reports'
);
select is(
  jsonb_array_length(api.list_report_dashboards('00000000-0000-4000-8000-000000000001')),
  0,
  'the member''s private dashboard is invisible to the owner'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
set local role authenticated;

select is(
  jsonb_array_length(api.list_reports('00000000-0000-4000-8000-000000000001')),
  0,
  'another organization sees none of the reports'
);
select throws_ok(
  $$select api.run_report('00000000-0000-4000-8000-000000000001', '{"entity":"deals","measures":[{"key":"n","agg":"count"}]}')$$,
  '42501',
  'you cannot run reports in this organization',
  'another organization cannot run a report in Acme'
);
select throws_ok(
  $$select api.delete_report((select id from ids where name = 'shared'))$$,
  'P0002',
  null,
  'another organization''s report answers as a missing one'
);
select throws_ok(
  $$select api.run_saved_report((select id from ids where name = 'globex'))$$,
  '22023',
  'no report entity has this key',
  'the Globex owner runs their own shared report as themselves'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select is(
  api.delete_report((select id from ids where name = 'shared')),
  true,
  'the owner deletes their report'
);
reset role;

select * from finish();
rollback;
