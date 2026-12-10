-- Publishing a saved view (BS-I24). Ann (…a1) owns Acme (…0001) and Ben (…a2)
-- is a member (supabase/seed.sql). Only a holder of saved_views.publish can
-- publish a tenant view; inside a version a column is never removed or
-- retyped; unpublishing hides the view at once and keeps its contract.
begin;
select plan(17);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

-- Ann, the owner.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into ids
select 'tenant_view', (better_supabase.upsert_view('00000000-0000-4000-8000-000000000001', 'invoices', 'Open invoices', 'table', 'tenant', null, '{"query":{}}', null) ->> 'id')::uuid;
insert into ids
select 'user_view', (better_supabase.upsert_view('00000000-0000-4000-8000-000000000001', 'invoices', 'Mine', 'table', 'user', null, '{}', null) ->> 'id')::uuid;

select throws_ok(
  format($$select better_supabase.publish_view(%L, 'mine', 'A personal view', '[{"name":"number","type":"text"}]')$$, (select id from ids where name = 'user_view')),
  '22023',
  'only a tenant view can be published',
  'a personal view cannot be published'
);
select throws_ok(
  format($$select better_supabase.publish_view(%L, 'Bad Name', 'x', '[{"name":"number","type":"text"}]')$$, (select id from ids where name = 'tenant_view')),
  '22023',
  null,
  'a tool name is lower snake case'
);
select throws_ok(
  format($$select better_supabase.publish_view(%L, 'open_invoices', 'x', '[{"name":"number","type":"blob"}]')$$, (select id from ids where name = 'tenant_view')),
  '22023',
  null,
  'a column type must be known'
);
select throws_ok(
  format($$select better_supabase.publish_view(%L, 'open_invoices', 'x', '[{"name":"number","type":"text"},{"name":"number","type":"text"}]')$$, (select id from ids where name = 'tenant_view')),
  '22023',
  'a column name appears twice',
  'a column name cannot repeat'
);

select is(
  (better_supabase.publish_view((select id from ids where name = 'tenant_view'), 'open_invoices', 'Invoices not yet paid', '[{"name":"number","type":"text"},{"name":"total","type":"number"}]', 500) ->> 'version')::int,
  1,
  'an owner publishes a tenant view at version 1'
);
select is(
  jsonb_array_length(better_supabase.list_published_views('00000000-0000-4000-8000-000000000001')),
  1,
  'the published view is listed'
);

-- A column cannot be removed or retyped inside a version.
select throws_ok(
  format($$select better_supabase.publish_view(%L, 'open_invoices', 'x', '[{"name":"number","type":"text"}]')$$, (select id from ids where name = 'tenant_view')),
  'PT409',
  null,
  'removing a column inside a version fails'
);
select throws_ok(
  format($$select better_supabase.publish_view(%L, 'open_invoices', 'x', '[{"name":"number","type":"text"},{"name":"total","type":"text"}]')$$, (select id from ids where name = 'tenant_view')),
  'PT409',
  null,
  'retyping a column inside a version fails'
);
select is(
  (better_supabase.publish_view((select id from ids where name = 'tenant_view'), 'open_invoices', 'Invoices not yet paid', '[{"name":"number","type":"text"},{"name":"total","type":"number"},{"name":"due","type":"date"}]') ->> 'version')::int,
  1,
  'adding a column keeps the version'
);
select is(
  (better_supabase.publish_view((select id from ids where name = 'tenant_view'), 'open_invoices', 'Invoices not yet paid', '[{"name":"number","type":"text"}]', null, 2) ->> 'version')::int,
  2,
  'a higher version may remove a column'
);
select throws_ok(
  format($$select better_supabase.publish_view(%L, 'open_invoices', 'x', '[{"name":"number","type":"text"}]', null, 1)$$, (select id from ids where name = 'tenant_view')),
  '22023',
  'the version cannot go down',
  'the version cannot go down'
);

-- A published view cannot move to another scope or list.
select throws_ok(
  format($$select better_supabase.upsert_view('00000000-0000-4000-8000-000000000001', 'invoices', 'Open invoices', 'table', 'user', null, '{}', %L)$$, (select id from ids where name = 'tenant_view')),
  '22023',
  null,
  'a published view cannot become personal'
);

-- Ben, a member without saved_views.publish.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  jsonb_array_length(better_supabase.list_published_views('00000000-0000-4000-8000-000000000001')),
  1,
  'a member sees the published view'
);
select throws_ok(
  format($$select better_supabase.unpublish_view(%L)$$, (select id from ids where name = 'tenant_view')),
  '42501',
  null,
  'a member cannot unpublish'
);
select is(
  better_supabase.log_view_run((select id from ids where name = 'tenant_view'), 12, 'csv'),
  true,
  'a member logs a read of a published view'
);

-- Ann unpublishes.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  better_supabase.unpublish_view((select id from ids where name = 'tenant_view')),
  true,
  'an owner unpublishes'
);
select is(
  better_supabase.get_published_view('00000000-0000-4000-8000-000000000001', 'open_invoices'),
  null,
  'an unpublished view is gone at once'
);

select * from finish();
rollback;
