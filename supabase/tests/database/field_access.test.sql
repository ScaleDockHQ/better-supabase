-- Field access as the fixture installs it: no record type declares a guarded
-- column (blocks.field-access.on is empty), so every column reads and writes
-- as the row's policies allow, and asking for a record type the config does
-- not declare fails with FIELD_ACCESS_TYPE_UNKNOWN instead of answering an
-- empty mask. Acme (…0001) has the member …a2; Globex (…0002) has the owner
-- …a3 (supabase/seed.sql). Masking a guarded column in the read view and the
-- trigger that refuses a write to one are covered by the PGlite tests in
-- packages/better-supabase/tests/sql/modules, which declare a type.
begin;
select plan(9);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select is(
  api.field_access_rules(),
  '[]'::jsonb,
  'the fixture declares no field access rules'
);
select is(
  better_supabase.field_access_map('customers', '00000000-0000-4000-8000-000000000001', '{"name":"Ada","email":"ada@example.com"}'),
  '{"name":{"read":true,"write":true},"email":{"read":true,"write":true}}'::jsonb,
  'a column no rule guards is readable and writable'
);
select is(
  better_supabase.field_mask_patch('customers', '00000000-0000-4000-8000-000000000001'),
  '{}'::jsonb,
  'the read view masks no column of an undeclared type'
);
select throws_ok(
  $$select api.field_permissions('00000000-0000-4000-8000-000000000001', 'customers')$$,
  '22023',
  'No field access is declared for this record type',
  'a member asking for an undeclared type gets FIELD_ACCESS_TYPE_UNKNOWN'
);
select throws_ok(
  $$select api.masked_record('customers', '00000000-0000-4000-8000-0000000000c1')$$,
  '22023',
  'No field access is declared for this record type',
  'a masked read of an undeclared type is refused, not answered unmasked'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.field_permissions('00000000-0000-4000-8000-000000000001', 'customers')$$,
  '22023',
  'No field access is declared for this record type',
  'another organization gets the same refusal for Acme'
);

reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;

select throws_ok(
  $$select api.field_permissions('00000000-0000-4000-8000-000000000001', 'customers')$$,
  '42501',
  null,
  'an anonymous caller cannot ask for field permissions'
);
select throws_ok(
  $$select api.masked_record('customers', '00000000-0000-4000-8000-0000000000c1')$$,
  '42501',
  null,
  'an anonymous caller cannot read a masked record'
);
select throws_ok(
  $$select api.field_access_rules()$$,
  '42501',
  null,
  'an anonymous caller cannot read the rules'
);
reset role;

select * from finish();
rollback;
