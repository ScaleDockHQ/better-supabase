begin;
select plan(9);

insert into better_supabase.permissions (key)
values ('custom_fields.manage'), ('contacts.write')
on conflict do nothing;
insert into better_supabase.role_permissions (role_id, permission_id)
select r.id, p.id from better_supabase.roles r, better_supabase.permissions p
where r.key = 'member' and p.key = 'custom_fields.manage'
on conflict do nothing;
delete from better_supabase.role_permissions rp
using better_supabase.roles r, better_supabase.permissions p
where rp.role_id = r.id and rp.permission_id = p.id
  and r.key = 'member' and p.key = 'contacts.write';

create temporary table vw_field (id uuid) on commit drop;
create temporary table vw_value (id uuid) on commit drop;
grant all on vw_field, vw_value to authenticated;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into vw_field
select (better_supabase.upsert_field_definition(
  '00000000-0000-4000-8000-000000000001', 'person', 'value_write_nick', 'Nickname', 'text', false
) ->> 'id')::uuid;

select throws_ok(
  $$select better_supabase.set_field_value(
    '00000000-0000-4000-8000-000000000001', 'ledger_note', 'vw-1', (select id from vw_field), 'x'
  )$$,
  '42501',
  'not allowed to set fields on this record',
  'a record type without a write check refuses even the owner'
);

insert into vw_value
select (better_supabase.set_field_value(
  '00000000-0000-4000-8000-000000000001', 'contact', 'vw-c', (select id from vw_field), 'first'
) ->> 'id')::uuid;

select isnt(
  (select id from vw_value),
  null,
  'the owner, who holds contacts.write, sets a value on a contact'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select throws_ok(
  $$select better_supabase.set_field_value(
    '00000000-0000-4000-8000-000000000001', 'contact', 'vw-c', (select id from vw_field), 'second'
  )$$,
  '42501',
  'not allowed to set fields on this record',
  'custom_fields.manage alone does not set a value on a record the caller cannot change'
);
select throws_ok(
  $$select better_supabase.update_field_value((select id from vw_value), 'second')$$,
  '42501',
  'not allowed to set fields on this record',
  'nor change one'
);
select throws_ok(
  $$select better_supabase.delete_field_value((select id from vw_value))$$,
  '42501',
  'not allowed to delete fields on this record',
  'nor delete one'
);
select throws_ok(
  $$select better_supabase.set_field_value(
    '00000000-0000-4000-8000-000000000001', 'ledger_note', 'vw-1', (select id from vw_field), 'x'
  )$$,
  '42501',
  'not allowed to set fields on this record',
  'nor set one on a record type without a write check'
);

reset role;
insert into better_supabase.role_permissions (role_id, permission_id)
select r.id, p.id from better_supabase.roles r, better_supabase.permissions p
where r.key = 'member' and p.key = 'contacts.write'
on conflict do nothing;
set local role authenticated;

select lives_ok(
  $$select better_supabase.update_field_value((select id from vw_value), 'second')$$,
  'with the key valueWrite maps contact to, the member changes the value'
);
select is(
  (select e ->> 'text' from jsonb_array_elements(
    better_supabase.get_field_values('00000000-0000-4000-8000-000000000001', 'contact', 'vw-c')) e
    where e ->> 'id' = (select id::text from vw_value)),
  'second',
  'the changed value reads back'
);
select ok(
  better_supabase.delete_field_value((select id from vw_value)),
  'and deletes it'
);

select * from finish();
rollback;
