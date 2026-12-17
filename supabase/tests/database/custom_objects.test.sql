-- The custom-objects module on the fixture's access contract. The owner of Acme
-- (…00a1) defines a vehicle object and stores records; the database refuses
-- data that does not fit the fields and a duplicate unique value. A member of
-- Acme (…00a2) writes records but cannot change the definition, and the owner
-- of Globex (…00a3) sees nothing of Acme's. Filters, sorts and keyset paging
-- are covered by tests/sql/modules/custom-objects-db.test.ts over PGlite.
begin;
select plan(20);

select is(
  (select count(*) from pg_catalog.pg_tables
   where schemaname = 'better_supabase'
     and tablename in ('custom_objects', 'custom_object_fields', 'custom_object_records',
       'custom_object_unique_values', 'custom_object_index_values')
     and rowsecurity),
  5::bigint,
  'the custom-objects tables have RLS enabled'
);
select table_privs_are('better_supabase', 'custom_object_records', 'anon', '{}'::text[],
  'anon has no privileges on records');
select table_privs_are('better_supabase', 'custom_object_records', 'authenticated', array['SELECT'],
  'signed-in users read records through the read policy and write through the functions');
select table_privs_are('better_supabase', 'custom_object_unique_values', 'authenticated', '{}'::text[],
  'the unique values are not readable by users');
select function_privs_are('better_supabase', 'custom_object_check_data', array['uuid', 'uuid', 'jsonb', 'jsonb'], 'authenticated', '{}'::text[],
  'the data check is not callable by users');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select set_config('test.object', better_supabase.create_custom_object(
  '00000000-0000-4000-8000-000000000001', 'vehicle', 'Vehicle', 'Vehicles', 'car', 'plate',
  '[{"key":"plate","label":"Plate","type":"text","required":true,"unique":true},
    {"key":"mileage","label":"Mileage","type":"number","indexed":true},
    {"key":"fuel","label":"Fuel","type":"select","settings":{"options":[{"value":"diesel"},{"value":"electric"}]}},
    {"key":"customer","label":"Customer","type":"relation","target":"customer"}]'::jsonb
) ->> 'id', true);
select set_config('test.record', better_supabase.create_custom_object_record(
  '00000000-0000-4000-8000-000000000001', 'vehicle',
  '{"plate":"AB-123-C","mileage":1200,"fuel":"diesel","customer":"00000000-0000-4000-8000-00000000a001"}'::jsonb
) ->> 'id', true);

select is(
  (select title from better_supabase.custom_object_records where id = current_setting('test.record')::uuid),
  'AB-123-C',
  'the record takes its title from the title field'
);
select throws_ok(
  $$select better_supabase.create_custom_object_record('00000000-0000-4000-8000-000000000001', 'vehicle', '{"plate":"X-1","colour":"red"}')$$,
  '22023', null,
  'an unknown field is refused'
);
select throws_ok(
  $$select better_supabase.create_custom_object_record('00000000-0000-4000-8000-000000000001', 'vehicle', '{"mileage":5}')$$,
  '22023', null,
  'a required field is required'
);
select throws_ok(
  $$select better_supabase.create_custom_object_record('00000000-0000-4000-8000-000000000001', 'vehicle', '{"plate":"X-2","fuel":"petrol"}')$$,
  '22023', null,
  'a select takes only its options'
);
select throws_ok(
  $$select better_supabase.create_custom_object_record('00000000-0000-4000-8000-000000000001', 'vehicle', '{"plate":"X-3","customer":"00000000-0000-4000-8000-00000000a003"}')$$,
  '22023', null,
  'a relation to a customer of another organization is refused'
);
select throws_ok(
  $$select better_supabase.create_custom_object_record('00000000-0000-4000-8000-000000000001', 'vehicle', '{"plate":"AB-123-C"}')$$,
  'PT409', null,
  'a unique value is taken once per object'
);
select throws_ok(
  $$select better_supabase.update_custom_object_record(current_setting('test.record')::uuid, '{"mileage":1}', '2000-01-01')$$,
  'BS409', null,
  'a stale expectedVersion is refused'
);
select throws_ok(
  $$select better_supabase.update_custom_object_field(current_setting('test.object')::uuid, 'mileage', '{"type":"date"}')$$,
  'PT409', null,
  'a type change that stored values do not fit is refused'
);
select is(
  jsonb_array_length(better_supabase.list_custom_object_records(
    '00000000-0000-4000-8000-000000000001', 'vehicle', '[{"field":"mileage","op":"gte","value":1000}]'
  ) -> 'items'),
  1,
  'a range filter on an indexed field finds the record'
);
reset role;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select throws_ok(
  $$select better_supabase.create_custom_object('00000000-0000-4000-8000-000000000001', 'truck', 'Truck', 'Trucks')$$,
  '42501', null,
  'a member cannot define an object'
);
select is(
  better_supabase.create_custom_object_record(
    '00000000-0000-4000-8000-000000000001', 'vehicle', '{"plate":"MEMBER-1"}'
  ) ->> 'title',
  'MEMBER-1',
  'a member writes records'
);
reset role;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;
select is(
  (select count(*)::int from better_supabase.custom_object_records),
  0,
  'a member of another organization reads no records'
);
select is(
  better_supabase.get_custom_object_record(current_setting('test.record')::uuid),
  null,
  'nor one by its id'
);
select throws_ok(
  $$select better_supabase.create_custom_object_record('00000000-0000-4000-8000-000000000001', 'vehicle', '{"plate":"G-1"}')$$,
  'P0002', null,
  'nor writes into its objects'
);
reset role;

select is(
  (select count(*)::int from better_supabase.custom_object_unique_values
   where record_id = current_setting('test.record')::uuid),
  1,
  'the unique value of the record is kept in its side table'
);

select * from finish();
rollback;
