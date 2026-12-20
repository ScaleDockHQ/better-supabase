-- Managing custom fields does not let a caller make a sensitive field readable
-- to everyone: turning sensitive off needs the field's sensitive permission
-- (custom_fields.read_sensitive when it names none). …00a1 owns Acme (…0001)
-- and …00a2 is a member, who gets custom_fields.manage here.
begin;
select plan(3);

insert into better_supabase.permissions (key)
values ('custom_fields.manage')
on conflict do nothing;
insert into better_supabase.role_permissions (role_id, permission_id)
select r.id, p.id from better_supabase.roles r, better_supabase.permissions p
where r.key = 'member' and p.key = 'custom_fields.manage'
on conflict do nothing;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select lives_ok(
  $$select better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'person', 'iban_flag', 'IBAN', 'text', true)$$,
  'the owner adds a sensitive field'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select throws_ok(
  $$select better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'person', 'iban_flag', 'IBAN', 'text', false)$$,
  '42501',
  'only a holder of the sensitive permission may make a field not sensitive',
  'a manager without the sensitive permission cannot make it not sensitive'
);
select lives_ok(
  $$select better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'person', 'iban_flag', 'IBAN number', 'text', true)$$,
  'but may relabel it while it stays sensitive'
);

select * from finish();
rollback;
