-- Stored import mappings (imports.options.mappingProfiles). The admin (…00a1)
-- of Acme (…0001) saves and reads a mapping with an optimistic version; the
-- owner of another organization (…00a3) gets the same refusal for Acme's
-- stored mapping as for a source with none. Run with `supabase test db`.
begin;
select plan(7);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  better_supabase.save_import_mapping('00000000-0000-4000-8000-000000000001', 'mapping-access', '{"Name": "displayName"}'::jsonb, null) ->> 'version',
  '1',
  'the admin saves a first mapping'
);
select throws_ok(
  $$select better_supabase.save_import_mapping('00000000-0000-4000-8000-000000000001', 'mapping-access', '{}'::jsonb, null)$$,
  'PT409',
  'the mapping changed since it was read; read it again',
  'a second first save is a conflict'
);
select is(
  better_supabase.get_import_mapping('00000000-0000-4000-8000-000000000001', 'mapping-access') -> 'mapping' ->> 'Name',
  'displayName',
  'the admin reads the stored mapping'
);
select is(
  (select count(*)::int from better_supabase.import_mappings where source = 'mapping-access'),
  1,
  'the admin reads the row through RLS'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.get_import_mapping('00000000-0000-4000-8000-000000000001', 'mapping-access')$$,
  '42501', null,
  'another organization cannot read the stored mapping'
);
select throws_ok(
  $$select better_supabase.get_import_mapping('00000000-0000-4000-8000-000000000001', 'no-such-source')$$,
  '42501', null,
  'and gets the same answer for a source with none'
);
select is(
  (select count(*)::int from better_supabase.import_mappings where source = 'mapping-access'),
  0,
  'and sees no row through RLS'
);

select * from finish();
rollback;
