-- Custom fields scoped to a parent record (ADR 1295): a field scoped to one
-- pipeline applies only to that pipeline's deals, and page_deals filters and
-- sorts on custom values. The admin (…00a1) owns Acme (…0001).
begin;
select plan(19);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
insert into better_supabase.pipelines (id, tenant_id, subject_type, key, name)
values
  ('00000000-0000-4000-8000-00000000d0a1', '00000000-0000-4000-8000-000000000001', 'deal', 'scope-a', 'Scope A'),
  ('00000000-0000-4000-8000-00000000d0a2', '00000000-0000-4000-8000-000000000001', 'deal', 'scope-b', 'Scope B');
insert into better_supabase.pipeline_stages (id, tenant_id, pipeline_id, key, name, category, outcome)
values
  ('00000000-0000-4000-8000-00000000d2a1', '00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000d0a1', 'open', 'Open', 'open', 'open'),
  ('00000000-0000-4000-8000-00000000d2b1', '00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000d0a2', 'open', 'Open', 'open', 'open');
insert into better_supabase.deals (id, tenant_id, number, identifier, name, amount, currency, expected_close_on, pipeline_id, stage_id)
values
  ('00000000-0000-4000-8000-00000000d1a1', '00000000-0000-4000-8000-000000000001', 9301, 'SC-1', 'Alpha', 100, 'EUR', current_date, '00000000-0000-4000-8000-00000000d0a1', '00000000-0000-4000-8000-00000000d2a1'),
  ('00000000-0000-4000-8000-00000000d1a2', '00000000-0000-4000-8000-000000000001', 9302, 'SC-2', 'Bravo', 200, 'EUR', current_date, '00000000-0000-4000-8000-00000000d0a1', '00000000-0000-4000-8000-00000000d2a1'),
  ('00000000-0000-4000-8000-00000000d1b1', '00000000-0000-4000-8000-000000000001', 9303, 'SC-3', 'Charlie', 300, 'EUR', current_date, '00000000-0000-4000-8000-00000000d0a2', '00000000-0000-4000-8000-00000000d2b1');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

create temporary table f (name text, id uuid) on commit drop;
grant all on f to authenticated;
insert into f
select 'region', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'deal', 'region', 'Region', 'text', false) ->> 'id')::uuid;
insert into f
select 'seats', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'deal', 'seats', 'Seats', 'number', false) ->> 'id')::uuid;
insert into f
select 'secret', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'deal', 'secret', 'Secret', 'text', true) ->> 'id')::uuid;

select is(
  better_supabase.scope_field_definition((select id from f where name = 'region'), 'pipeline', '00000000-0000-4000-8000-00000000d0a1') ->> 'id',
  (select id::text from f where name = 'region'),
  'a field can be scoped to one pipeline'
);
select throws_ok(
  $$select better_supabase.scope_field_definition((select id from f where name = 'seats'), 'project', 'p-1')$$,
  '22023', null,
  'a scope type the record type does not declare is refused'
);
select throws_ok(
  $$select better_supabase.scope_field_definition((select id from f where name = 'seats'), 'pipeline', null)$$,
  '22023', null,
  'a scope needs both its type and its id'
);

select is(
  (select jsonb_agg(d ->> 'key' order by d ->> 'key') from jsonb_array_elements(
    better_supabase.list_subject_field_definitions('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1a1')) d
    where d ->> 'key' in ('region', 'seats')),
  '["region", "seats"]'::jsonb,
  'a deal in the pipeline gets the scoped and the tenant-wide field'
);
select is(
  (select jsonb_agg(d ->> 'key' order by d ->> 'key') from jsonb_array_elements(
    better_supabase.list_subject_field_definitions('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1b1')) d
    where d ->> 'key' in ('region', 'seats')),
  '["seats"]'::jsonb,
  'a deal in another pipeline gets only the tenant-wide field'
);

select lives_ok(
  $$select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1a1', (select id from f where name = 'region'), 'EMEA')$$,
  'the scoped field is set on a deal of its pipeline'
);
select throws_ok(
  $$select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1b1', (select id from f where name = 'region'), 'EMEA')$$,
  '22023', null,
  'the scoped field is refused on a deal of another pipeline'
);

select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1a2', (select id from f where name = 'region'), 'APAC');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1a1', (select id from f where name = 'seats'), '9');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1a2', (select id from f where name = 'seats'), '10');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1b1', (select id from f where name = 'seats'), '100');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1a1', (select id from f where name = 'secret'), 'hush');

select is(
  (select jsonb_agg(d ->> 'name') from jsonb_array_elements(
    better_supabase.page_deals('00000000-0000-4000-8000-000000000001', '{"fields":{"region":"EMEA"}}')) d),
  '["Alpha"]'::jsonb,
  'page_deals filters on a custom field value'
);
select is(
  (select jsonb_agg(d ->> 'name' order by d ->> 'name') from jsonb_array_elements(
    better_supabase.page_deals('00000000-0000-4000-8000-000000000001', '{"fields":{"region":["EMEA","APAC"]}}')) d),
  '["Alpha", "Bravo"]'::jsonb,
  'a list of values matches any of them'
);
select is(
  (select jsonb_agg(d ->> 'name') from jsonb_array_elements(
    better_supabase.page_deals('00000000-0000-4000-8000-000000000001', '{"fields":{"region":"EMEA","seats":"10"}}')) d),
  null,
  'two fields must both match'
);
select is(
  (select jsonb_agg(d ->> 'name') from jsonb_array_elements(
    better_supabase.page_deals('00000000-0000-4000-8000-000000000001', '{"sort":"fieldNumber","sortField":"seats","direction":"desc","filters":{}}')) d
    where d ->> 'name' in ('Alpha', 'Bravo', 'Charlie')),
  '["Charlie", "Bravo", "Alpha"]'::jsonb,
  'page_deals sorts numerically on a custom field'
);
select is(
  (select jsonb_agg(d ->> 'name') from jsonb_array_elements(
    better_supabase.page_deals('00000000-0000-4000-8000-000000000001', '{"sort":"field","sortField":"region"}')) d
    where d ->> 'name' in ('Alpha', 'Bravo', 'Charlie')),
  '["Charlie", "Bravo", "Alpha"]'::jsonb,
  'page_deals sorts by a text field, a deal without a value first'
);
select is(
  (select count(*) from jsonb_array_elements(
    better_supabase.page_deals('00000000-0000-4000-8000-000000000001', '{"fields":{"secret":"hush"}}')) d),
  0::bigint,
  'a sensitive field never filters'
);
select throws_ok(
  $$select better_supabase.page_deals('00000000-0000-4000-8000-000000000001', '{"sort":"field","sortField":"secret"}')$$,
  '22023', null,
  'a sensitive field never sorts'
);
select is(
  (select count(*) from jsonb_array_elements(
    better_supabase.get_field_values('00000000-0000-4000-8000-000000000001', 'deal', '00000000-0000-4000-8000-00000000d1a1')) v),
  3::bigint,
  'a record reads the values of the fields that apply to it'
);
select is(
  (select jsonb_build_object(
    'a1', (select jsonb_agg(e ->> 'key' order by e ->> 'key') from jsonb_array_elements(res -> '00000000-0000-4000-8000-00000000d1a1') e),
    'b1', (select jsonb_agg(e ->> 'key' order by e ->> 'key') from jsonb_array_elements(res -> '00000000-0000-4000-8000-00000000d1b1') e)
  ) from (
    select better_supabase.get_field_values_for_subjects(
      '00000000-0000-4000-8000-000000000001',
      'deal',
      array['00000000-0000-4000-8000-00000000d1a1', '00000000-0000-4000-8000-00000000d1b1']
    ) as res
  ) q),
  '{"a1": ["region", "seats"], "b1": ["seats"]}'::jsonb,
  'batch read applies parent scope per deal and excludes sensitive fields'
);

-- The import target of field values holds the same scope.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select lives_ok(
  $$select better_supabase.import_field_value(gen_random_uuid(),
    jsonb_build_object('tenant', '00000000-0000-4000-8000-000000000001', 'data',
      jsonb_build_object('subjectType', 'deal', 'subjectId', '00000000-0000-4000-8000-00000000d1a1', 'field', 'region', 'value', 'LATAM')),
    '00000000-0000-4000-8000-00000000d1a1')$$,
  'an import sets the scoped field on a deal of its pipeline'
);
select throws_ok(
  $$select better_supabase.import_field_value(gen_random_uuid(),
    jsonb_build_object('tenant', '00000000-0000-4000-8000-000000000001', 'data',
      jsonb_build_object('subjectType', 'deal', 'subjectId', '00000000-0000-4000-8000-00000000d1b1', 'field', 'region', 'value', 'LATAM')),
    '00000000-0000-4000-8000-00000000d1b1')$$,
  '22023', null,
  'an import refuses the scoped field on a deal of another pipeline'
);
select is(
  (select count(*) from better_supabase.field_values where subject_id = '00000000-0000-4000-8000-00000000d1a1' and value_text = 'LATAM'),
  1::bigint,
  'the imported value replaced the earlier one'
);

select * from finish();
rollback;
